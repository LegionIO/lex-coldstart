# frozen_string_literal: true

require 'legion/extensions/coldstart/settings'

module Legion
  module Extensions
    module Coldstart
      module Helpers
        # The owner obtains fresh grants, and its local matcher checks each
        # grant against the requested scope. Only opaque supporting revisions
        # can leave this decision. Never retain passages, paths or cue text.
        module Reference
          extend Legion::Settings::Helper

          module_function

          def candidates(scope:, references:, cues:, matcher:, **)
            config = settings
            return [] unless config[:enabled].equal?(true)
            return [] unless digest?(scope) && references.is_a?(Array) && cues.is_a?(Array) && cues.any?

            limit = config[:max_references]
            take = config[:max_candidates]
            unless limit.is_a?(Integer) && limit.between?(1, Legion::Extensions::Coldstart::MAX_REFERENCES) &&
                   take.is_a?(Integer) && take.between?(1, Legion::Extensions::Coldstart::MAX_CANDIDATES)
              raise ArgumentError, 'invalid extensions.coldstart reference limits'
            end

            matches = references.first(limit).filter_map do |reference|
              match = matcher.call(scope: scope, reference: reference, cues: cues).first
              evidence(match, cues)
            end
            matches.sort_by { |item| [-item[:matched_count], item[:document_id], item[:id]] }
                   .uniq { |item| item[:document_id] }.first(take)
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
