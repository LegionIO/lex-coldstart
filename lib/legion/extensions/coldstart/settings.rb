# frozen_string_literal: true

require 'legion/settings'

module Legion
  module Extensions
    module Coldstart
      def self.default_settings(**)
        {
          imprint_entropy_baseline:     50,
          imprint_ramp_length:          50,
          imprint_max_multiplier:       3.0,
          imprint_safety_bound_seconds: 2_592_000
        }
      end

      module Settings
        # The standalone imprint helper may load before host registration.
        def self.imprint(configured:, **)
          raise ArgumentError, 'extensions.coldstart must be a hash' unless configured.is_a?(Hash)

          policy = Legion::Extensions::Coldstart.default_settings.merge(configured)
          %i[imprint_entropy_baseline imprint_ramp_length].each do |key|
            value = policy[key]
            raise ArgumentError, "extensions.coldstart.#{key} must be a positive integer" unless value.is_a?(Integer) && value.positive?
          end

          total = policy[:imprint_entropy_baseline] + policy[:imprint_ramp_length]
          raise ArgumentError, 'imprint window exceeds exact observation precision' if total > (1 << Float::MANT_DIG)

          peak = policy[:imprint_max_multiplier]
          raise ArgumentError, 'extensions.coldstart.imprint_max_multiplier must be finite and at least 1' unless finite?(value: peak) && peak >= 1

          seconds = policy[:imprint_safety_bound_seconds]
          unless finite?(value: seconds) && seconds.positive?
            raise ArgumentError, 'extensions.coldstart.imprint_safety_bound_seconds must be finite and positive'
          end

          policy.merge(window_length: total).freeze
        end

        def self.finite?(value:, **)
          (value.is_a?(Integer) || value.is_a?(Float)) && value.to_f.finite?
        end
      end
    end
  end
end
