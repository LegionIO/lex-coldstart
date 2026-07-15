# frozen_string_literal: true

module Legion
  module Extensions
    module Coldstart
      module Runners
        module Coldstart
          include Legion::Extensions::Helpers::Lex if Legion::Extensions.const_defined?(:Helpers, false) &&
                                                      Legion::Extensions::Helpers.const_defined?(:Lex, false)

          def begin_imprint(force: false, **)
            bootstrap.load_firmware
            bootstrap.begin_imprint(force: force)
            mul = bootstrap.current_multiplier
            log.info "[coldstart] imprint begun: force=#{force} multiplier=#{mul}x"
            {
              started:            true,
              imprint_active:     bootstrap.imprint_active?,
              multiplier:         mul,
              observation_count:  bootstrap.observation_count,
              calibration_state:  bootstrap.calibration_state
            }
          end

          def record_observation(**)
            bootstrap.record_observation
            log.debug "[coldstart] observation: count=#{bootstrap.observation_count} " \
                      "calibration=#{bootstrap.calibration_state} layer=#{bootstrap.current_layer}"
            {
              observation_count:  bootstrap.observation_count,
              calibration_state:  bootstrap.calibration_state,
              current_layer:      bootstrap.current_layer,
              current_multiplier: bootstrap.current_multiplier
            }
          end

          def coldstart_progress(**)
            progress = bootstrap.progress
            log.debug "[coldstart] progress: #{progress.inspect}"
            progress
          end

          def imprint_active?(**)
            active = bootstrap.imprint_active?
            log.debug "[coldstart] imprint_active?=#{active}"
            { active: active }
          end

          def current_multiplier(**)
            multiplier = bootstrap.current_multiplier
            active = bootstrap.imprint_active?
            log.debug "[coldstart] multiplier=#{multiplier} imprint_active=#{active}"
            { multiplier: multiplier, imprint_active: active }
          end

          private

          def bootstrap
            Helpers::Bootstrap.instance
          end
        end
      end
    end
  end
end
