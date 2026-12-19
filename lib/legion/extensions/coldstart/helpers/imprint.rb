# frozen_string_literal: true

require 'legion/extensions/coldstart/settings'

module Legion
  module Extensions
    module Coldstart
      module Helpers
        module Imprint
          extend Legion::Settings::Helper

          LAYERS = %i[firmware imprint_window continuous_learning].freeze
          BOOTSTRAP_TRACE_TYPES = %i[identity semantic procedural].freeze

          module_function

          def imprint_active?(started_at:, observation_count:, **)
            window(started_at: started_at, observation_count: observation_count)[:imprint_active]
          end

          def imprint_progress(started_at:, observation_count:, **)
            window(started_at: started_at, observation_count: observation_count)[:imprint_progress]
          end

          # Only the caller's relationship-specific, accepted observations count.
          # Wall time, idle ticks and the shared bootstrap cannot supply evidence.
          def initiative_uncertainty(imprint:, **)
            count = imprint.fetch(:observations_count, nil) if imprint.is_a?(Hash)
            return 1.0 unless count.is_a?(Integer) && count >= 0

            policy = Legion::Extensions::Coldstart::Settings.imprint(configured: settings)
            total = policy[:window_length]
            1.0 - count.clamp(0, total).fdiv(total)
          end

          def current_multiplier(started_at:, observation_count:, **)
            window(started_at: started_at, observation_count: observation_count)[:current_multiplier]
          end

          def current_layer(started_at:, observation_count:, **)
            window(started_at: started_at, observation_count: observation_count)[:current_layer]
          end

          # A progress report uses a single policy, even when settings change
          # between observations. Only the legacy bootstrap accepts numeric text.
          def window(started_at:, observation_count:, **)
            policy = Legion::Extensions::Coldstart::Settings.imprint(configured: settings)
            total = policy[:window_length]
            count = started_at ? observation_count.to_f.clamp(0, total) : total
            remaining = (total - count).fdiv(policy[:imprint_ramp_length]).clamp(0.0, 1.0)
            {
              imprint_active:     count < total,
              imprint_progress:   count.fdiv(total),
              current_multiplier: 1.0 + (remaining * (policy[:imprint_max_multiplier] - 1.0)),
              current_layer:      count < total ? :imprint_window : :continuous_learning,
              calibration_state:  calibration(started_at: started_at, count: count, policy: policy)
            }
          end

          def calibration(started_at:, count:, policy:, **)
            return :not_started unless started_at
            return :imprinting if count < policy[:imprint_entropy_baseline]

            count < policy[:window_length] ? :consolidating : :calibrated
          end

          def safety_bound_exceeded?(started_at:, **)
            return false unless started_at

            policy = Legion::Extensions::Coldstart::Settings.imprint(configured: settings)
            (Time.now.utc - started_at) > policy[:imprint_safety_bound_seconds]
          end
        end
      end
    end
  end
end
