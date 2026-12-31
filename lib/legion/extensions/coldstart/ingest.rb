# frozen_string_literal: true

require 'legion/extensions/coldstart/helpers/claude_parser'
require 'legion/extensions/coldstart/helpers/local_import'

module Legion
  module Extensions
    module Coldstart
      # Explicit previews and opted-in local imports. The runner registry must never
      # expose a file reader or a shared-store writer to a task payload.
      class Ingest
        include Legion::Logging::Helper

        def ingest_file(file_path:, store_traces: false, agent_id: nil, **)
          unless store_traces.equal?(false) || store_traces.equal?(true)
            log.warn 'action=preview_file status=rejected reason=owner_required'
            return { success: false, error: :owner_required, traces: [], traces_parsed: 0, traces_stored: 0 }
          end

          preview = preview_ingest(file_path: file_path)
          return preview unless store_traces.equal?(true)
          return preview.merge(committed: false, traces_stored: 0, traces: []) unless preview[:success]

          result = Legion::Extensions::Coldstart::Helpers::LocalImport.new.commit(traces: preview[:traces], agent_id: agent_id)
          preview.merge(result)
        end

        def preview_ingest(file_path:, **)
          started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
          log.debug 'action=preview_file store_traces=false'
          unless markdown_file?(file_path)
            log.warn 'action=preview_file status=rejected reason=file_not_found'
            return { success: false, error: 'file not found' }
          end

          bounds = limits
          traces = read_document(file_path, bounds[:max_file_bytes], bounds[:max_traces])
          unless traces
            log.warn 'action=preview_file status=rejected reason=invalid_document'
            return { success: false, error: :invalid_document, traces: [], traces_stored: 0 }
          end

          elapsed_ms = ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - started) * 1000).round(2)
          log.info "action=preview_file parsed=#{traces.size} elapsed_ms=#{elapsed_ms}"
          { success: true, file: file_path, file_type: Legion::Extensions::Coldstart::Helpers::ClaudeParser.detect_file_type(file_path),
            traces_parsed: traces.size, traces_stored: 0, traces: traces }
        end

        def ingest_directory(dir_path:, pattern: '**/{CLAUDE,MEMORY}.md', store_traces: false, agent_id: nil, **)
          unless store_traces.equal?(false) || store_traces.equal?(true)
            log.warn 'action=preview_directory status=rejected reason=owner_required'
            return { success: false, error: :owner_required, traces: [], total_parsed: 0, total_stored: 0, files_found: 0 }
          end

          preview = directory_preview(dir_path: dir_path, pattern: pattern)
          return preview unless store_traces.equal?(true)
          return preview.merge(committed: false) unless preview[:success]

          result = Legion::Extensions::Coldstart::Helpers::LocalImport.new.commit(traces: preview[:traces], agent_id: agent_id)
          preview.merge(result.except(:traces_stored), total_stored: result[:traces_stored])
        end

        private

        def directory_preview(dir_path:, pattern:)
          started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
          log.debug 'action=preview_directory store_traces=false'
          failure = { success: false, traces: [], total_parsed: 0, total_stored: 0, files_found: 0 }
          unless File.directory?(dir_path) && canonical?(dir_path)
            log.warn 'action=preview_directory status=rejected reason=directory_not_found'
            return failure.merge(error: 'directory not found')
          end

          bounds = limits
          files = discover(dir_path, pattern, bounds)
          unless files
            log.warn 'action=preview_directory status=rejected reason=limit_exceeded'
            return failure.merge(error: :limit_exceeded)
          end

          traces = []
          files.each do |path|
            items = read_document(path, bounds[:max_file_bytes], bounds[:max_traces] - traces.size)
            unless items
              log.warn 'action=preview_directory status=rejected reason=invalid_document'
              return failure.merge(error: :invalid_document)
            end

            traces.concat(items)
          end
          elapsed_ms = ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - started) * 1000).round(2)
          log.info "action=preview_directory files=#{files.size} parsed=#{traces.size} elapsed_ms=#{elapsed_ms}"
          { success: true, directory: dir_path, files_found: files.size, total_parsed: traces.size, total_stored: 0, files: files, traces: traces }
        end

        def limits
          config = Legion::Extensions::Coldstart.settings[:ingest]
          bounds = {
            max_file_bytes: Legion::Extensions::Coldstart::MAX_FILE_BYTES,
            max_files:      Legion::Extensions::Coldstart::MAX_FILES,
            max_entries:    Legion::Extensions::Coldstart::MAX_ENTRIES,
            max_traces:     Legion::Extensions::Coldstart::MAX_TRACES
          }
          bounds.each do |key, maximum|
            next if config[key].is_a?(Integer) && config[key].between?(1, maximum)

            raise ArgumentError, "extensions.coldstart.ingest.#{key} must be an integer in 1..#{maximum}"
          end
          config
        end

        def markdown_file?(path)
          File.extname(path).casecmp?('.md') && File.file?(path) && canonical?(path)
        end

        # Platform prefixes such as macOS /var may be symlinks. Reject only
        # symlink components introduced below the first real path component.
        def canonical?(path)
          expanded = File.expand_path(path)
          return false if File.symlink?(expanded)

          real_component_seen = false
          cursor = File::SEPARATOR
          expanded.split(File::SEPARATOR).drop(1).each do |component|
            cursor = File.join(cursor, component)
            if File.symlink?(cursor)
              return false if real_component_seen
            else
              real_component_seen = true
            end
          end
          true
        end

        # Match the caller's glob against relative names. Never use it to
        # construct a filesystem path or let a glob expand outside the root.
        def discover(root, pattern, bounds)
          resolved_root = File.realpath(root)
          directories = ['']
          files = []
          remaining = bounds[:max_entries]
          (remaining + 1).times do
            relative = directories.shift
            break unless relative

            directory = File.join(root, relative)
            return nil unless canonical?(directory)

            Dir.each_child(directory) do |name|
              return nil if remaining.zero?

              remaining -= 1
              next if name.start_with?('.')

              path = relative.empty? ? name : File.join(relative, name)
              full = File.join(root, path)
              next if File.symlink?(full) || Legion::Extensions::Coldstart::Helpers::ClaudeParser.skip_path?("#{full}/")
              next unless inside_resolved_root?(full, resolved_root)

              if File.directory?(full)
                directories << path
              elsif markdown_file?(full) && File.fnmatch?(pattern, path, File::FNM_PATHNAME | File::FNM_EXTGLOB)
                return nil if files.size == bounds[:max_files]

                files << full
              end
            end
          end
          files.sort
        end

        def inside_resolved_root?(path, resolved_root)
          resolved = File.realpath(path)
          resolved == resolved_root || resolved.start_with?("#{resolved_root}#{File::SEPARATOR}")
        rescue Errno::ENOENT, Errno::ELOOP => e
          handle_exception(e, level: :warn, operation: :coldstart_path_containment)
          false
        end

        def read_document(path, limit, max_traces)
          return unless canonical?(path)

          File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
            next unless file.stat.file?

            content = file.read(limit + 1) || ''
            next if content.bytesize > limit

            content = content.dup.force_encoding(Encoding::UTF_8)
            next unless content.valid_encoding? && !content.include?("\0")

            Legion::Extensions::Coldstart::Helpers::ClaudeParser.parse_document(content: content, file_path: path, max_traces: max_traces)
          end
        end
      end
    end
  end
end
