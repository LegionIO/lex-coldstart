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
    end
  end
end

# GAIA and Self can require the imprint helper before extension discovery.
Legion::Settings.get.load_module_settings(extensions: { coldstart: Legion::Extensions::Coldstart.default_settings })
