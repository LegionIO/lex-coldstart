# frozen_string_literal: true

require 'legion/extensions/coldstart/helpers/imprint'
require 'legion/data/local'
require 'legion/data/helper'
require 'legion/logging/helper'
require 'concurrent/atomic/atomic_reference'

Legion::Data::Local.register_migrations(name: :coldstart, path: File.expand_path('../local_migrations', __dir__))

module Legion
  module Extensions
    module Coldstart
      module Helpers
        class Bootstrap
          include Legion::Data::Helper
          include Legion::Settings::Helper
          include Legion::Logging::Helper

          UNVERIFIED = { containment: false, authority: false, privacy: false }.freeze
          EMPTY_STATE = { started_at: nil, observation_count: 0, firmware_loaded: false, calibration_state: :not_started }.freeze

          class << self
            include Legion::Data::Helper
            include Legion::Logging::Helper

            def instance(**)
              local = local_data_connected?
              @instance = new unless @instance && @local_storage == local
              @local_storage = local
              @instance
            end

            def reset!(**)
              @instance = nil
              @verification = nil
              @verifier = nil
            end

            # Only the in-process owner can install a block. A block returning
            # nil detaches the checks during shutdown or a mode switch.
            def verify_with(**, &verifier)
              raise ArgumentError, 'a local policy verifier is required' unless verifier

              @verified_local = local_data_connected?
              @verification = Object.new.freeze
              @verifier = verifier
              log.debug 'action=register_verifier scope=installation'
              nil
            end

            # The local owner replaces/clears this registration on lifecycle
            # changes. No database connection or replacement identity is retained.
            def verification(**)
              @verification if @verified_local == local_data_connected?
            end

            def firmware_checks(revision: verification, **)
              unless revision && Legion::Extensions::Coldstart.settings[:enabled].equal?(true)
                log.debug { "action=verify_firmware status=skipped reason=#{revision ? :disabled : :no_verifier}" }
                return UNVERIFIED
              end

              started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)

              verifier = @verifier if revision.equal?(verification)
              results = verifier&.call
              unless revision.equal?(verification) && results.is_a?(Hash)
                log.debug 'action=verify_firmware status=unverified reason=stale_or_missing_checks'
                return UNVERIFIED
              end

              checks = UNVERIFIED.to_h { |key, _value| [key, results.fetch(key, nil).equal?(true)] }.freeze
              elapsed_ms = ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - started) * 1000).round(2)
              log.debug { "action=verify_firmware checks=#{checks} elapsed_ms=#{elapsed_ms}" }
              checks
            rescue Sequel::Error, SystemCallError, IOError => e
              handle_exception(e, level: :warn, operation: :coldstart_firmware)
              UNVERIFIED
            end
          end

          def initialize(**)
            @local_storage = local_data_connected?
            @memory = Concurrent::AtomicReference.new(EMPTY_STATE)
          end

          def begin_imprint(force: false, **)
            log.debug { "action=begin_imprint force=#{force} storage=#{@local_storage ? :local : :memory}" }
            verified_change do |current|
              next current if current[:started_at] && current[:firmware_loaded] && !force

              current.merge(started_at: force ? Time.now.utc : current[:started_at] || Time.now.utc,
                            observation_count: force ? 0 : current[:observation_count], firmware_loaded: true)
            end
          end

          def load_firmware(**)
            started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            report = verified_change { |current| current.merge(firmware_loaded: true) }
            elapsed_ms = ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - started) * 1000).round(2)
            log.info "action=load_firmware outcome=#{report[:reason] || :ready} elapsed_ms=#{elapsed_ms}"
            report
          end

          # Keep the caller's original opaque occurrence id. Receipt and count
          # are separate writes: a duplicate never attempts another count.
          def accept_observation(event_id:, **)
            unless event_id.instance_of?(String) && event_id.ascii_only? && event_id.match?(/\A[0-9a-f]{64}\z/)
              raise ArgumentError, 'event_id must be an opaque SHA-256 digest'
            end

            started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            log.debug 'action=accept_observation scope=installation'
            unless settings[:enabled].equal?(true)
              log.debug 'action=accept_observation status=skipped reason=disabled'
              return { success: false, recorded: false, reason: :disabled }
            end
            unless @local_storage && local_data_connected?
              log.warn 'action=accept_observation status=skipped reason=storage_unavailable'
              return { success: false, recorded: false, reason: :storage_unavailable }
            end

            operation = :receipt
            recorded = false
            require 'legion/extensions/coldstart/local_models/receipt'
            configuration = settings
            Legion::Extensions::Coldstart::Helpers::Imprint.validate!(current: configuration)
            operation = :receipt
            recorded = nil
            recorded = Legion::Data::Model::Local::Coldstart::Receipt.record(event_id: event_id)
            unless recorded
              log.info 'action=accept_observation recorded=false duplicate=true'
              return { success: true, recorded: false, duplicate: true }
            end

            operation = :state
            current = Legion::Data::Model::Local::Coldstart::BootstrapState.read_state
            Legion::Data::Model::Local::Coldstart::BootstrapState.write_state(state: EMPTY_STATE) unless current
            operation = :count
            state = Legion::Data::Model::Local::Coldstart::BootstrapState.increment_observation(
              baseline: configuration[:imprint_entropy_baseline],
              total:    configuration[:imprint_entropy_baseline] + configuration[:imprint_ramp_length]
            )
            elapsed_ms = ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - started) * 1000).round(2)
            log.info "action=accept_observation recorded=#{recorded} observations=#{state[:observation_count]} elapsed_ms=#{elapsed_ms}"
            { success: true, recorded: true, duplicate: false, observation_count: state[:observation_count] }
          rescue Sequel::Error, SystemCallError, IOError => e
            handle_exception(e, level: :warn, operation: :coldstart_accept_observation)
            { success: false, complete: false, recorded: recorded, reason: :persistence_failed, failed_operation: operation,
              event_id: event_id, observation_count: nil }
          end

          # Explicit local clients may still record a manual observation.
          def record_observation(**)
            started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            log.debug 'action=record_observation source=manual'
            report = verified_change do |current|
              next current unless current[:started_at] && current[:firmware_loaded]

              current.merge(observation_count: current[:observation_count] + 1)
            end
            report[:reason] ||= :imprint_unavailable unless report[:started] && report[:firmware_loaded]
            elapsed_ms = ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - started) * 1000).round(2)
            log.info "action=record_observation outcome=#{report[:reason] || :recorded} observations=#{report[:observation_count]} elapsed_ms=#{elapsed_ms}"
            report
          end

          def started_at(**) = read_state[:started_at]
          def observation_count(**) = read_state[:observation_count]
          def firmware_loaded(**) = ready?(read_state, self.class.firmware_checks)
          def imprint_active?(**) = progress[:imprint_active]
          def current_multiplier(**) = progress[:current_multiplier]
          def current_layer(**) = progress[:current_layer]
          def calibration_state(**) = progress[:calibration_state]

          def progress(**)
            started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)
            report = snapshot(read_state, self.class.firmware_checks)
            elapsed_ms = ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - started) * 1000).round(2)
            log.debug do
              "action=coldstart_progress stage=#{report[:calibration_state]} active=#{report[:imprint_active]} " \
                "observations=#{report[:observation_count]} firmware_loaded=#{report[:firmware_loaded]} elapsed_ms=#{elapsed_ms}"
            end
            report
          end

          def verified_change(&)
            revision = self.class.verification
            checks = self.class.firmware_checks(revision: revision)
            return unavailable(checks, :disabled) unless settings[:enabled].equal?(true)
            return unavailable(checks, :firmware_unavailable) unless checks.values.all?

            state = change(revision: revision, &)
            return unavailable(checks, :state_changed) if state.equal?(false)
            return unavailable(UNVERIFIED, :firmware_unavailable) unless state && revision.equal?(self.class.verification)

            snapshot(state, checks)
          end

          def unavailable(checks, reason)
            if reason == :disabled
              log.debug 'action=verify_imprint status=skipped reason=disabled'
            else
              log.warn "action=verify_imprint status=blocked reason=#{reason} failed_checks=#{checks.reject { |_, passed| passed }.keys.join(',')}"
            end
            snapshot(read_state, checks).merge(reason: reason)
          end

          def window(state)
            report = Legion::Extensions::Coldstart::Helpers::Imprint.window(started_at: state[:started_at], observation_count: state[:observation_count])
            report[:calibration_state] = state[:calibration_state] unless state[:started_at]
            report
          end

          def ready?(state, checks)
            settings[:enabled].equal?(true) && state[:firmware_loaded] && checks.values.all?
          end

          def snapshot(state, checks)
            ready = ready?(state, checks)
            report = window(state)
            report[:imprint_progress] = 0.0 unless state[:started_at]
            report.merge!(current_layer: :firmware, imprint_active: false, current_multiplier: 1.0) unless ready
            report.merge(scope: :installation, firmware_loaded: ready, firmware_checks: checks, started: !state[:started_at].nil?,
                         observation_count: state[:observation_count])
          end

          # One conditional row write; a concurrent change is surfaced rather
          # than overwritten or automatically retried.
          def change(revision: nil, **)
            raise Sequel::DatabaseError, 'local storage mode changed' unless @local_storage == local_data_connected?

            Legion::Extensions::Coldstart::Helpers::Imprint.validate!
            persisted = read_persisted_state if @local_storage
            current = @local_storage ? persisted || EMPTY_STATE : @memory.get
            proposed = yield(current)
            return current if proposed == current

            candidate = proposed.merge(calibration_state: window(proposed)[:calibration_state])
            return unless revision.nil? || revision.equal?(self.class.verification)

            return save(candidate, expected: persisted) if @local_storage
            return if local_data_connected?
            return false unless @memory.compare_and_set(current, candidate)

            candidate
          end

          def save(state, expected: nil, **)
            require 'legion/extensions/coldstart/local_models/bootstrap_state'
            Legion::Data::Model::Local::Coldstart::BootstrapState.write_state(state: state, expected: expected)
          end

          def read_state
            raise Sequel::DatabaseError, 'local storage mode changed' unless @local_storage == local_data_connected?

            @local_storage ? read_persisted_state || EMPTY_STATE : @memory.get
          end

          def read_persisted_state(**)
            require 'legion/extensions/coldstart/local_models/bootstrap_state'
            Legion::Data::Model::Local::Coldstart::BootstrapState.read_state
          end
        end
      end
    end
  end
end
