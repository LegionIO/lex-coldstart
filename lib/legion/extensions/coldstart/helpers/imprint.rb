# frozen_string_literal: true

require 'legion/extensions/coldstart/settings'
require 'legion/logging/helper'

module Legion
  module Extensions
    module Coldstart
      module Helpers
        module Imprint
          extend Legion::Settings::Helper
          extend Legion::Logging::Helper

          LAYERS = %i[firmware imprint_window continuous_learning].freeze
          BOOTSTRAP_TRACE_TYPES = %i[identity semantic procedural].freeze

          module_function

          def imprint_active?(started_at:, observation_count:, **)
            window(started_at: started_at, observation_count: observation_count)[:imprint_active]
          end

          def imprint_progress(started_at:, observation_count:, **)
            window(started_at: started_at, observation_count: observation_count)[:imprint_progress]
          end

          # Report only this relationship's accepted observations. A creation
          # timestamp by itself supplies no evidence of a conversation.
          def relationship(observations_count:, started_at:, **)
            raise ArgumentError, 'observations_count must be a nonnegative integer' unless observations_count.is_a?(Integer) && observations_count >= 0
            raise ArgumentError, 'started_at is required for observed relationships' if observations_count.positive? && !started_at

            report = window(started_at: started_at, observation_count: observations_count)
            log.debug do
              "action=relationship_imprint observations=#{observations_count} active=#{report[:imprint_active]} " \
                "stage=#{observations_count.zero? ? :not_started : report[:calibration_state]} multiplier=#{report[:current_multiplier]}"
            end
            {
              observations_count: observations_count,
              active:             report[:imprint_active],
              multiplier:         report[:current_multiplier],
              calibration_state:  observations_count.zero? ? :not_started : report[:calibration_state],
              uncertainty:        observations_count.zero? ? 1.0 : 1.0 - report[:imprint_progress]
            }
          end

          # Only the caller's relationship-specific, accepted observations count.
          # Wall time, idle ticks and the shared bootstrap cannot supply evidence.
          def initiative_uncertainty(imprint:, **)
            initiative_context(imprint: imprint).fetch(:uncertainty)
          end

          def initiative_context(imprint:, **)
            count = imprint.fetch(:observations_count, nil) if imprint.is_a?(Hash)
            unless count.is_a?(Integer) && count >= 0
              log.debug 'action=initiative_context stage=not_started reason=no_observation_count'
              return { calibration_state: :not_started, uncertainty: 1.0 }
            end

            current = settings
            validate!(current: current)
            baseline = current[:imprint_entropy_baseline]
            total = baseline + current[:imprint_ramp_length]
            stage = count.zero? ? :not_started : calibration(count: count, baseline: baseline, total: total)
            uncertainty = 1.0 - [count, total].min.fdiv(total)
            log.debug { "action=initiative_context observations=#{count} stage=#{stage} uncertainty=#{uncertainty}" }
            { calibration_state: stage, uncertainty: uncertainty }
          end

          def current_multiplier(started_at:, observation_count:, **)
            window(started_at: started_at, observation_count: observation_count)[:current_multiplier]
          end

          def current_layer(started_at:, observation_count:, **)
            window(started_at: started_at, observation_count: observation_count)[:current_layer]
          end

          # Keep one settings snapshot for the report, even across a reload.
          # Only the legacy bootstrap accepts numeric text.
          def window(started_at:, observation_count:, **)
            current = settings
            validate!(current: current)
            baseline = current[:imprint_entropy_baseline]
            ramp = current[:imprint_ramp_length]
            total = baseline + ramp
            count = started_at ? observation_count.to_f.clamp(0, total) : total
            remaining = (total - count).fdiv(ramp).clamp(0.0, 1.0)
            {
              imprint_active:     count < total,
              imprint_progress:   count.fdiv(total),
              current_multiplier: 1.0 + (remaining * (current[:imprint_max_multiplier] - 1.0)),
              current_layer:      count < total ? :imprint_window : :continuous_learning,
              calibration_state:  started_at ? calibration(count: count, baseline: baseline, total: total) : :not_started
            }
          end

          def safety_bound_exceeded?(started_at:, **)
            return false unless started_at

            current = settings
            validate!(current: current)
            (Time.now.utc - started_at) > current[:imprint_safety_bound_seconds]
          end

          def calibration(count:, baseline:, total:)
            return :imprinting if count < baseline

            count < total ? :consolidating : :calibrated
          end
          private_class_method :calibration

          def validate!(current: settings, **)
            raise ArgumentError, 'extensions.coldstart must be a hash' unless current.is_a?(Hash)

            %i[imprint_entropy_baseline imprint_ramp_length].each do |key|
              value = current[key]
              raise ArgumentError, "extensions.coldstart.#{key} must be a positive integer" unless value.is_a?(Integer) && value.positive?
            end

            total = current[:imprint_entropy_baseline] + current[:imprint_ramp_length]
            raise ArgumentError, 'imprint window exceeds exact observation precision' if total > (1 << Float::MANT_DIG)

            peak = current[:imprint_max_multiplier]
            raise ArgumentError, 'extensions.coldstart.imprint_max_multiplier must be finite and at least 1' unless finite?(peak) && peak >= 1

            seconds = current[:imprint_safety_bound_seconds]
            return if finite?(seconds) && seconds.positive?

            raise ArgumentError, 'extensions.coldstart.imprint_safety_bound_seconds must be finite and positive'
          end

          def finite?(value)
            (value.is_a?(Integer) || value.is_a?(Float)) && value.to_f.finite?
          end
          private_class_method :finite?
        end
      end
    end
  end
end
