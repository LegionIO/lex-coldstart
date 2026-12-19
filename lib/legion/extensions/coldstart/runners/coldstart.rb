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
            progress = bootstrap.progress
            log.info "[coldstart] imprint begun: force=#{force} multiplier=#{progress[:current_multiplier]}x"
            {
              started:           true,
              imprint_active:    progress[:imprint_active],
              multiplier:        progress[:current_multiplier],
              observation_count: progress[:observation_count],
              calibration_state: progress[:calibration_state]
            }
          end

          def record_observation(**)
            bootstrap.record_observation
            progress = bootstrap.progress
            log.debug "[coldstart] observation: count=#{progress[:observation_count]} " \
                      "calibration=#{progress[:calibration_state]} layer=#{progress[:current_layer]}"
            progress.slice(:observation_count, :calibration_state, :current_layer, :current_multiplier)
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
            progress = bootstrap.progress
            multiplier = progress[:current_multiplier]
            active = progress[:imprint_active]
            log.debug "[coldstart] multiplier=#{multiplier} imprint_active=#{active}"
            { multiplier: multiplier, imprint_active: active }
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
