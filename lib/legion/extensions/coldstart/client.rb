# frozen_string_literal: true

require 'legion/extensions/coldstart/runners/coldstart'

module Legion
  module Extensions
    module Coldstart
      class Client
        include Legion::Extensions::Coldstart::Runners::Coldstart

        # Manual reset and manual counts are local client operations only.
        def begin_imprint(force: false, **)
          return super() unless force.equal?(true)

          started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
          state = Legion::Extensions::Coldstart::Helpers::Bootstrap.instance.begin_imprint(force: true)
          elapsed_ms = ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - started) * 1000).round(2)
          log.info "action=begin_imprint force=true outcome=#{state[:reason] || :ready} observations=#{state[:observation_count]} elapsed_ms=#{elapsed_ms}"
          state.merge(success: !state.key?(:reason), multiplier: state[:current_multiplier])
        end

        def record_observation(**)
          state = Legion::Extensions::Coldstart::Helpers::Bootstrap.instance.record_observation
          state.slice(:observation_count, :calibration_state, :current_layer, :current_multiplier, :reason).merge(success: !state.key?(:reason))
        end
      end
    end
  end
end
