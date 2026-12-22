# frozen_string_literal: true

require 'legion/extensions/coldstart/helpers/bootstrap'
require 'legion/logging/helper'

module Legion
  module Extensions
    module Coldstart
      module Runners
        module Coldstart
          # The standalone client can run before the host injects its Lex helpers.
          include Legion::Logging::Helper
          extend self

          def begin_imprint(force: false, **)
            progress = bootstrap.begin_imprint(force: force, load_firmware: true)
            log.info "[coldstart] imprint begun: force=#{force} multiplier=#{progress[:current_multiplier]}x"
            {
              success:           true,
              started:           true,
              imprint_active:    progress[:imprint_active],
              multiplier:        progress[:current_multiplier],
              observation_count: progress[:observation_count],
              calibration_state: progress[:calibration_state]
            }
          end

          def record_observation(**)
            progress = bootstrap.record_observation
            log.debug "[coldstart] observation: count=#{progress[:observation_count]} " \
                      "calibration=#{progress[:calibration_state]} layer=#{progress[:current_layer]}"
            progress.slice(:observation_count, :calibration_state, :current_layer, :current_multiplier).merge(success: true)
          end

          def coldstart_progress(**)
            progress = bootstrap.progress
            log.debug "[coldstart] progress: #{progress.inspect}"
            progress.merge(success: true)
          end

          def imprint_active?(**)
            active = bootstrap.imprint_active?
            log.debug "[coldstart] imprint_active?=#{active}"
            { success: true, active: active }
          end

          def current_multiplier(**)
            progress = bootstrap.progress
            multiplier = progress[:current_multiplier]
            active = progress[:imprint_active]
            log.debug "[coldstart] multiplier=#{multiplier} imprint_active=#{active}"
            { success: true, multiplier: multiplier, imprint_active: active }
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
