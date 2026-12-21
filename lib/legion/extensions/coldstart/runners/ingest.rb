# frozen_string_literal: true

require 'legion/extensions/coldstart/helpers/bootstrap'
require 'legion/extensions/coldstart/helpers/claude_parser'
require 'legion/logging/helper'

module Legion
  module Extensions
    module Coldstart
      module Runners
        module Ingest
          include Legion::Logging::Helper
          extend self

          # Ingest a single Claude memory or CLAUDE.md file into agentic memory traces.
          # If lex-agentic-memory is not loaded, returns the parsed traces without storing.
          #
          # @param file_path [String] absolute path to the markdown file
          # @param store_traces [Boolean] whether to store into agentic memory (default: true)
          # @return [Hash] { success:, file:, file_type:, traces_parsed:, traces_stored:, traces: }
          def ingest_file(file_path:, store_traces: true, **)
            unless File.exist?(file_path)
              log.warn "[coldstart:ingest] file not found: #{file_path}"
              return { success: false, file: file_path, error: 'file not found' }
            end

            candidates = Legion::Extensions::Coldstart::Helpers::ClaudeParser.parse_file(file_path)
            file_type = Legion::Extensions::Coldstart::Helpers::ClaudeParser.detect_file_type(file_path)
            log.info "[coldstart:ingest] parsed #{candidates.size} traces from #{file_path} (#{file_type})"

            result = store_candidates(candidates: candidates, store_traces: store_traces)

            {
              success:       result[:success],
              file:          file_path,
              file_type:     file_type,
              traces_parsed: candidates.size,
              traces_stored: result[:traces].size,
              traces:        result[:traces].empty? ? candidates : result[:traces]
            }
          end

          # Ingest all CLAUDE.md and MEMORY.md files under a directory.
          #
          # @param dir_path [String] absolute path to the directory
          # @param pattern [String] glob pattern (default: '**/{CLAUDE,MEMORY}.md')
          # @param store_traces [Boolean] whether to store into agentic memory (default: true)
          # @return [Hash] { success:, directory:, files_found:, total_parsed:, total_stored:, files: }
          def ingest_directory(dir_path:, pattern: '**/{CLAUDE,MEMORY}.md', store_traces: true, **)
            unless Dir.exist?(dir_path)
              log.warn "[coldstart:ingest] directory not found: #{dir_path}"
              return { success: false, directory: dir_path, error: 'directory not found' }
            end

            candidates = Legion::Extensions::Coldstart::Helpers::ClaudeParser.parse_directory(dir_path, pattern: pattern)
            files = candidates.map { |c| c[:source_file] }.uniq
            log.info "[coldstart:ingest] parsed #{candidates.size} traces from #{files.size} files in #{dir_path}"

            result = store_candidates(candidates: candidates, store_traces: store_traces)

            {
              success:      result[:success],
              directory:    dir_path,
              files_found:  files.size,
              total_parsed: candidates.size,
              total_stored: result[:traces].size,
              files:        files
            }
          end

          # Preview what traces would be created from a file without storing them.
          #
          # @param file_path [String] absolute path to the markdown file
          # @return [Hash] { success:, file:, file_type:, traces: }
          def preview_ingest(file_path:, **)
            return { success: false, file: file_path, error: 'file not found' } unless File.exist?(file_path)

            candidates = Legion::Extensions::Coldstart::Helpers::ClaudeParser.parse_file(file_path)
            file_type = Legion::Extensions::Coldstart::Helpers::ClaudeParser.detect_file_type(file_path)

            {
              success:   true,
              file:      file_path,
              file_type: file_type,
              traces:    candidates
            }
          end

          private

          def store_candidates(candidates:, store_traces:)
            # Trace storage is an optional extension. Parsing also works without it.
            return { success: true, traces: [] } unless store_traces && defined?(Legion::Extensions::Agentic::Memory::Trace::Client)

            limit = Legion::Extensions::Coldstart.settings[:ingest][:coactivation_limit]
            maximum = Legion::Extensions::Coldstart::MAX_LINKED_TRACES_PER_SECTION
            unless limit.is_a?(Integer) && limit.between?(0, maximum)
              raise ArgumentError, "extensions.coldstart.ingest.coactivation_limit must be an integer in 0..#{maximum}"
            end

            imprint = Legion::Extensions::Coldstart::Helpers::Bootstrap.instance.imprint_active?
            store = Legion::Extensions::Agentic::Memory::Trace.shared_store
            client = Legion::Extensions::Agentic::Memory::Trace::Client.new(store: store)
            stored = candidates.filter_map do |candidate|
              result = client.store_trace(
                type:                candidate[:trace_type],
                content_payload:     candidate[:content_payload],
                domain_tags:         candidate[:domain_tags],
                origin:              candidate[:origin],
                confidence:          candidate[:confidence],
                imprint_active:      imprint,
                emotional_valence:   candidate[:emotional_valence],
                emotional_intensity: candidate[:emotional_intensity]
              )
              [candidate, result] if result[:trace_id]
            rescue Sequel::DatabaseError, IOError => e
              handle_exception(e, level: :warn, operation: :store_trace)
              nil
            end

            coactivate_section_traces(stored: stored, store: store, limit: limit)
            store.flush
            log.info "[coldstart:ingest] stored #{stored.size} traces (imprint_active=#{imprint})"
            { success: stored.size == candidates.size, traces: stored.map(&:last) }
          end

          def coactivate_section_traces(stored:, store:, limit:)
            return if limit < 2 || stored.size < 2

            groups = stored.group_by { |candidate, _| [candidate[:source_file], candidate[:heading_slug]] }

            coactivations = 0
            groups.each_value do |entries|
              entries.first(limit).map { |_, trace| trace[:trace_id] }.combination(2).each do |id_a, id_b|
                store.record_coactivation(id_a, id_b)
                coactivations += 1
              end
            end

            log.debug "[coldstart:ingest] co-activated #{coactivations} trace pairs across #{groups.size} sections"
          rescue Sequel::DatabaseError, IOError => e
            handle_exception(e, level: :warn, operation: :coactivate_section_traces)
          end
        end
      end
    end
  end
end
