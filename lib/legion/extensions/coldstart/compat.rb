# frozen_string_literal: true

require 'legion/extensions/coldstart/ingest'
require 'legion/logging/helper'

module Legion
  module Extensions
    module Coldstart
      module Compat
        # LegionIO 1.9.52 extends an object with this module. Keep it outside
        # runners/ and instance-only so the job builder cannot expose file reads.
        # Remove once the minimum host uses Coldstart::Ingest.new.
        module Ingest
          include Legion::Logging::Helper

          def preview_ingest(file_path:, **)
            result = Legion::Extensions::Coldstart::Ingest.new.preview_ingest(file_path: file_path)
            result.slice(:success, :file_type, :traces, :error).merge(file: file_path)
          end

          def ingest_file(file_path:, store_traces: true, **)
            unless store_traces.equal?(false)
              log.warn 'action=legacy_ingest_file status=rejected reason=owner_required'
              return { success: false, traces_parsed: 0, traces_stored: 0, traces: [],
                       error: 'Shared imports are disabled. Upgrade LegionIO and use legionio coldstart ingest FILE --approve for an approved reference.' }
            end

            Legion::Extensions::Coldstart::Ingest.new.ingest_file(file_path: file_path, store_traces: false).merge(file: file_path)
          end

          def ingest_directory(dir_path:, pattern: '**/{CLAUDE,MEMORY}.md', store_traces: true, **)
            # The old CLI silently substitutes Dir.pwd when no path is supplied.
            unless store_traces.equal?(false) && dir_path.is_a?(String) && !dir_path.strip.empty? && File.expand_path(dir_path) != Dir.pwd
              log.warn 'action=legacy_ingest_directory status=rejected reason=explicit_preview_required'
              return { success: false, files_found: 0, total_parsed: 0, total_stored: 0, files: [],
                       error: 'Legacy directory imports and implicit scans are disabled. Upgrade LegionIO and use legionio coldstart preview PATH.' }
            end

            result = Legion::Extensions::Coldstart::Ingest.new.ingest_directory(
              dir_path: dir_path, pattern: pattern, store_traces: false
            )
            return { success: false, directory: dir_path, error: result.fetch(:error) } unless result[:success]

            result.except(:traces)
          end
        end
      end

      module Runners
        Ingest = Legion::Extensions::Coldstart::Compat::Ingest
      end
    end
  end
end
