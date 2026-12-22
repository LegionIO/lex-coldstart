# frozen_string_literal: true

require 'legion/settings'

module Legion
  module Extensions
    module Coldstart
      extend Legion::Settings::Helper

      # Bound the quadratic pairing operation to at most 45 links per section.
      MAX_LINKED_TRACES_PER_SECTION = 10

      def self.default_settings(**)
        {
          imprint_entropy_baseline:     50,
          imprint_ramp_length:          50,
          imprint_max_multiplier:       3.0,
          imprint_safety_bound_seconds: 2_592_000,
          ingest:                       {
            default_trace_type: :semantic,
            confidence:         0.7,
            coactivation_limit: MAX_LINKED_TRACES_PER_SECTION,
            sections:           {
              default:      { valence: 0.1, intensity: 0.3 },
              gotchas:      { valence: -0.4, intensity: 0.5 },
              hard_rules:   { intensity: 0.8 },
              architecture: { valence: 0.3, intensity: 0.4 },
              dependencies: { valence: 0.1, intensity: 0.3 }
            }
          }
        }
      end
    end
  end
end

# GAIA and Self can require the imprint helper before extension discovery.
Legion::Settings.get.load_module_settings(extensions: { coldstart: Legion::Extensions::Coldstart.default_settings })
