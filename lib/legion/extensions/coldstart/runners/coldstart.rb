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

          # The job accepts neither a reset flag nor policy assertions.
          def begin_imprint(**)
            started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            log.debug 'action=begin_imprint scope=installation'
            state = bootstrap.begin_imprint
            elapsed_ms = ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - started) * 1000).round(2)
            log.info "[coldstart] installation started=#{state[:started]} firmware_loaded=#{state[:firmware_loaded]} " \
                     "action=begin_imprint outcome=#{state[:reason] || :ready} observations=#{state[:observation_count]} elapsed_ms=#{elapsed_ms}"
            state.merge(success: !state.key?(:reason), multiplier: state[:current_multiplier])
          end

          def coldstart_progress(**)
            log.debug 'action=coldstart_progress scope=installation'
            bootstrap.progress.merge(success: true)
          end

          def imprint_active?(**)
            active = bootstrap.imprint_active?
            log.debug { "action=imprint_active active=#{active}" }
            { success: true, active: active }
          end

          def current_multiplier(**)
            progress = bootstrap.progress
            log.debug { "action=current_multiplier active=#{progress[:imprint_active]} multiplier=#{progress[:current_multiplier]}" }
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
