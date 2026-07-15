# frozen_string_literal: true

module Legion
  module Extensions
    module Coldstart
      module Helpers
        module Imprint
          # Three learning layers (spec: cold-start-spec.md)
          LAYERS = %i[firmware imprint_window continuous_learning].freeze

          # Interaction-denominated imprint parameters
          IMPRINT_ENTROPY_BASELINE = 50   # observations before window begins narrowing
          IMPRINT_RAMP_LENGTH      = 50   # additional observations over which multiplier ramps down
          IMPRINT_MAX_MULTIPLIER   = 3.0  # consolidation rate multiplier at full imprint
          IMPRINT_SAFETY_BOUND     = 30 * 86_400 # wall-clock safety: warn if window open >30 days

          # Self-play bootstrap parameters
          SELF_PLAY_ITERATIONS    = 100
          BOOTSTRAP_TRACE_TYPES   = %i[identity semantic procedural].freeze

          module_function

          def imprint_active?(started_at:, observation_count:)
            return false unless started_at

            observation_count < (IMPRINT_ENTROPY_BASELINE + IMPRINT_RAMP_LENGTH)
          end

          def imprint_progress(started_at:, observation_count:)
            return 1.0 unless started_at

            total = IMPRINT_ENTROPY_BASELINE + IMPRINT_RAMP_LENGTH
            [observation_count.to_f / total, 1.0].min
          end

          def current_multiplier(started_at:, observation_count:)
            return 1.0 unless started_at
            return IMPRINT_MAX_MULTIPLIER if observation_count < IMPRINT_ENTROPY_BASELINE

            ramp_progress = [(observation_count - IMPRINT_ENTROPY_BASELINE).to_f / IMPRINT_RAMP_LENGTH, 1.0].min
            IMPRINT_MAX_MULTIPLIER - ((IMPRINT_MAX_MULTIPLIER - 1.0) * ramp_progress)
          end

          def current_layer(started_at:, observation_count:)
            return :continuous_learning unless started_at

            if observation_count < (IMPRINT_ENTROPY_BASELINE + IMPRINT_RAMP_LENGTH)
              :imprint_window
            else
              :continuous_learning
            end
          end

          def safety_bound_exceeded?(started_at:)
            return false unless started_at

            (Time.now.utc - started_at) > IMPRINT_SAFETY_BOUND
          end
        end
      end
    end
  end
end
