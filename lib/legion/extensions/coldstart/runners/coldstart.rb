# frozen_string_literal: true

require 'legion/extensions/coldstart/helpers/bootstrap'
require 'legion/extensions/coldstart/helpers/local_routes'
require 'legion/logging/helper'

module Legion
  module Extensions
    module Coldstart
      module Runners
        module Coldstart
          include Legion::Logging::Helper

          extend self
          extend Legion::Extensions::Coldstart::Helpers::LocalRoutes

          # The standalone client can load without the host definition DSL.
          if Legion::Extensions.const_defined?(:Definitions, false)
            extend Legion::Extensions::Definitions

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

          # The job accepts neither a reset flag nor policy assertions.
          def begin_imprint(**)
            state = bootstrap.begin_imprint
            log.info "[coldstart] installation started=#{state[:started]} firmware_loaded=#{state[:firmware_loaded]}"
            state.merge(success: !state.key?(:reason), multiplier: state[:current_multiplier])
          end

          def coldstart_progress(**)
            bootstrap.progress.merge(success: true)
          end

          def imprint_active?(**)
            { success: true, active: bootstrap.imprint_active? }
          end

          def current_multiplier(**)
            progress = bootstrap.progress
            { success: true, multiplier: progress[:current_multiplier], imprint_active: progress[:imprint_active] }
          end

          private

          def bootstrap
            Legion::Extensions::Coldstart::Helpers::Bootstrap.instance
          end
        end
      end
    end
  end
end
