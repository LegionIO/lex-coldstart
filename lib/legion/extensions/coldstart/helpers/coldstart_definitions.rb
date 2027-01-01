# frozen_string_literal: true

require 'legion/extensions/coldstart/runners/coldstart'

module Legion
  module Extensions
    module Coldstart
      module Runners
        module Coldstart
          # The declarations are intentionally separate from the runner so a
          # client-first require can replay them during host discovery.
          # Native definitions live in this reloadable helper; methods live in
          # the runner required above. The cop checks only this physical file.
          # rubocop:disable-next Legion/Extension/DefinitionCallMismatched
          if Legion::Extensions.const_defined?(:Definitions, false)
            extend Legion::Extensions::Definitions unless respond_to?(:definition)

            definition :begin_imprint,
                       desc: 'Verify live controls and start or resume installation calibration.',
                       remote_invocable: false, mcp_exposed: false, idempotent: true,
                       inputs: {}, outputs: {
                         success: { type: :boolean }, started: { type: :boolean }, scope: { type: :symbol },
                         firmware_loaded: { type: :boolean }, firmware_checks: { type: :hash },
                         observation_count: { type: :integer }, calibration_state: { type: :symbol },
                         current_layer: { type: :symbol }, current_multiplier: { type: :float }, imprint_progress: { type: :float },
                         imprint_active: { type: :boolean }, multiplier: { type: :float }, reason: { type: :symbol }
                       }

            definition :coldstart_progress,
                       desc: 'Read the installation window and verify current firmware readiness.',
                       remote_invocable: false, mcp_exposed: false, idempotent: true,
                       inputs: {}, outputs: {
                         success: { type: :boolean }, scope: { type: :symbol }, started: { type: :boolean },
                         firmware_loaded: { type: :boolean }, firmware_checks: { type: :hash },
                         observation_count: { type: :integer }, calibration_state: { type: :symbol },
                         imprint_active: { type: :boolean }, imprint_progress: { type: :float },
                         current_layer: { type: :symbol }, current_multiplier: { type: :float }
                       }

            definition :imprint_active?,
                       desc: 'Report whether the installation currently permits imprinting.',
                       remote_invocable: false, mcp_exposed: false, idempotent: true,
                       inputs: {}, outputs: { success: { type: :boolean }, active: { type: :boolean } }

            definition :current_multiplier,
                       desc: 'Report the current installation multiplier.',
                       remote_invocable: false, mcp_exposed: false, idempotent: true,
                       inputs: {}, outputs: { success: { type: :boolean }, multiplier: { type: :float }, imprint_active: { type: :boolean } }
          end
        end
      end
    end
  end
end
