# frozen_string_literal: true

require 'legion/extensions/coldstart/helpers/claude_parser'

module Legion
  module Extensions
    module Coldstart
      # Explicit local previews only. The host's runner registry must never
      # expose a file reader or a shared-store writer to a task payload.
      class Ingest
        include Legion::Logging::Helper

        def ingest_file(file_path:, store_traces: false, **)
          started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
          log.debug { "action=preview_file store_traces=#{!store_traces.equal?(false)}" }
          unless store_traces.equal?(false)
            log.warn 'action=preview_file status=rejected reason=owner_required'
            return { success: false, error: :owner_required, traces: [], traces_parsed: 0, traces_stored: 0 }
          end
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

        def preview_ingest(file_path:, **)
          ingest_file(file_path: file_path, store_traces: false)
        end

        def ingest_directory(dir_path:, pattern: '**/{CLAUDE,MEMORY}.md', store_traces: false, **)
          started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
          log.debug { "action=preview_directory store_traces=#{!store_traces.equal?(false)}" }
          failure = { success: false, traces: [], total_parsed: 0, total_stored: 0, files_found: 0 }
          unless store_traces.equal?(false)
            log.warn 'action=preview_directory status=rejected reason=owner_required'
            return failure.merge(error: :owner_required)
          end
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

        private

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

        def canonical?(path)
          !File.symlink?(path) && File.realpath(path) == File.expand_path(path)
        end

        # Match the caller's glob against relative names. Never use it to
        # construct a filesystem path or let a glob expand outside the root.
        def discover(root, pattern, bounds)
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
