# frozen_string_literal: true

require 'legion/settings'

module Legion
  module Extensions
    module Coldstart
      extend Legion::Settings::Helper

      MAX_REFERENCES = 32
      MAX_CANDIDATES = 8
      MAX_FILE_BYTES = 1_048_576
      MAX_FILES = 64
      MAX_ENTRIES = 2048
      MAX_TRACES = 4096
      MAX_LINKED_TRACES_PER_SECTION = 10

      def self.default_settings(**)
        {
          enabled:                      true,
          max_references:               8,
          max_candidates:               3,
          imprint_entropy_baseline:     50,
          imprint_ramp_length:          50,
          imprint_max_multiplier:       3.0,
          imprint_safety_bound_seconds: 2_592_000,
          ingest:                       {
            default_trace_type: :semantic,
            confidence:         0.7,
            max_file_bytes:     262_144,
            max_files:          16,
            max_entries:        512,
            max_traces:         512,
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

# Standalone consumers can require the imprint helper before extension discovery.
Legion::Settings.get.load_module_settings(extensions: { coldstart: Legion::Extensions::Coldstart.default_settings })
