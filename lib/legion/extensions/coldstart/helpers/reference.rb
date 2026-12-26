# frozen_string_literal: true

require 'legion/extensions/coldstart/settings'
require 'legion/logging/helper'

module Legion
  module Extensions
    module Coldstart
      module Helpers
        # The owner obtains fresh grants, and its local matcher checks each
        # grant against the requested scope. Only opaque supporting revisions
        # can leave this decision. Never retain passages, paths or cue text.
        module Reference
          extend Legion::Settings::Helper
          extend Legion::Logging::Helper

          module_function

          def candidates(scope:, references:, cues:, matcher:, **)
            started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            config = settings
            unless config[:enabled].equal?(true)
              log.debug 'action=reference_candidates status=skipped reason=disabled'
              return []
            end
            unless digest?(scope) && references.is_a?(Array) && cues.is_a?(Array) && cues.any?
              log.debug 'action=reference_candidates status=skipped reason=missing_scope_or_inputs'
              return []
            end

            limit = config[:max_references]
            take = config[:max_candidates]
            unless limit.is_a?(Integer) && limit.between?(1, Legion::Extensions::Coldstart::MAX_REFERENCES) &&
                   take.is_a?(Integer) && take.between?(1, Legion::Extensions::Coldstart::MAX_CANDIDATES)
              raise ArgumentError, 'invalid extensions.coldstart reference limits'
            end

            log.debug { "action=reference_candidates references=#{references.size} cues=#{cues.size} limit=#{limit} take=#{take}" }
            matches = references.first(limit).filter_map do |reference|
              match = matcher.call(scope: scope, reference: reference, cues: cues).first
              evidence(match, cues)
            end
            selected = matches.sort_by { |item| [-item[:matched_count], item[:document_id], item[:id]] }
                              .uniq { |item| item[:document_id] }.first(take)
            elapsed_ms = ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - started) * 1000).round(2)
            log.info "action=reference_candidates matched=#{matches.size} selected=#{selected.size} elapsed_ms=#{elapsed_ms}"
            selected
          end

          def evidence(match, cues)
            return unless match.is_a?(Hash) && digest?(match[:document_id]) && digest?(match[:id])
            return unless match[:matched_cues].is_a?(Array) && match[:matched_cues].size.between?(1, cues.size)
            return unless (match[:matched_cues] - cues).empty?

            { document_id: match[:document_id], id: match[:id], matched_count: match[:matched_cues].uniq.size }
          end
          private_class_method :evidence

          def digest?(value)
            value.instance_of?(String) && value.ascii_only? && value.match?(/\A[0-9a-f]{64}\z/)
          end
          private_class_method :digest?
        end
      end
    end
  end
end
