# frozen_string_literal: true

require 'legion/extensions/coldstart/helpers/imprint'
require 'legion/data/local'
require 'legion/data/helper'
require 'legion/logging/helper'
require 'legion/extensions/coldstart/receipt_store'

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

          @instance_lock = Mutex.new

          class << self
            include Legion::Data::Helper
            include Legion::Logging::Helper

            def instance(**)
              @instance_lock.synchronize do
                connection = local_data_connection
                @instance = new unless @instance && connection.equal?(@connection)
                @connection = connection
                @instance
              end
            end

            def reset!(**)
              @instance_lock.synchronize do
                @connection = nil
                @instance = nil
              end
            end

            # Only the in-process owner can install a block. A block returning
            # nil detaches the checks during shutdown or a mode switch.
            def verify_with(**, &verifier)
              raise ArgumentError, 'a local policy verifier is required' unless verifier

              @instance_lock.synchronize do
                @verified_connection = local_data_connection
                @verification = Object.new.freeze
                @verifier = verifier
              end
              log.debug 'action=register_verifier scope=installation'
              nil
            end

            # The proof belongs to this connection and registration only.
            # Never hold the lifecycle lock while running a policy or doing I/O.
            def verification(**)
              @instance_lock.synchronize { @verification if @verified_connection.equal?(local_data_connection) }
            end

            def registration_lock_synchronize(**, &)
              @instance_lock.synchronize(&)
            end

            def current_verification(**)
              @verification
            end

            def firmware_checks(revision: verification, **)
              unless revision && Legion::Extensions::Coldstart.settings[:enabled].equal?(true)
                log.debug { "action=verify_firmware status=skipped reason=#{revision ? :disabled : :no_verifier}" }
                return UNVERIFIED
              end

              started = ::Process.clock_gettime(::Process::CLOCK_MONOTONIC)

              verifier = @instance_lock.synchronize { @verifier if revision.equal?(@verification) && @verified_connection.equal?(local_data_connection) }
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
            @database = local_data_connection
            @lock = Mutex.new
            @memory = EMPTY_STATE
          end

          def begin_imprint(force: false, **)
            log.debug { "action=begin_imprint force=#{force} storage=#{@database ? :local : :memory}" }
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

          # The owner calls this inside the same local transaction that
          # accepts a human occurrence. Keep only its opaque id for replay.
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
            unless local_data_connected? && @database.equal?(local_data_connection)
              log.warn 'action=accept_observation status=skipped reason=storage_unavailable'
              return { success: false, recorded: false, reason: :storage_unavailable }
            end

            require 'legion/extensions/coldstart/local_models/receipt'
            receipt_store = Legion::Extensions::Coldstart::ReceiptStore.new(database: @database)
            recorded = false
            state = change do |current|
              next current unless receipt_store.record(event_id: event_id)

              recorded = true
              current.merge(observation_count: current[:observation_count] + 1)
            end
            elapsed_ms = ((::Process.clock_gettime(::Process::CLOCK_MONOTONIC) - started) * 1000).round(2)
            log.info "action=accept_observation recorded=#{recorded} observations=#{state[:observation_count]} elapsed_ms=#{elapsed_ms}"
            { success: true, recorded: recorded, observation_count: state[:observation_count] }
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

          private

          def verified_change(&)
            revision = self.class.verification
            checks = self.class.firmware_checks(revision: revision)
            return unavailable(checks, :disabled) unless settings[:enabled].equal?(true)
            return unavailable(checks, :firmware_unavailable) unless checks.values.all?

            state = change(revision: revision, &)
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

          # Read under SQLite's writer reservation. A nested savepoint may
          # still roll back with the owner's transaction, so never cache rows.
          def change(revision: nil)
            raise Sequel::DatabaseError, 'local connection changed' unless @database.equal?(local_data_connection)

            unless @database
              return @lock.synchronize do
                current = @memory
                proposed = yield(current)
                next current if proposed == current

                candidate = proposed.merge(calibration_state: window(proposed)[:calibration_state])
                next nil unless publish_memory(candidate, revision: revision)

                candidate
              end
            end

            # Keep invalid configuration distinct from a database error.
            Legion::Extensions::Coldstart::Helpers::Imprint.validate!
            @database.transaction(mode: :immediate, savepoint: true) do
              current = read_state
              proposed = yield(current)
              next current if proposed == current

              saved = save(proposed.merge(calibration_state: window(proposed)[:calibration_state]))
              raise Sequel::Rollback if revision && !revision.equal?(self.class.verification)

              saved
            end
          end

          def publish_memory(candidate, revision:)
            self.class.registration_lock_synchronize do
              next false unless revision.nil? || revision.equal?(self.class.current_verification)
              next false unless local_data_connection.nil?

              @memory = candidate
              true
            end
          end

          def states
            raise Sequel::DatabaseError, 'local connection changed' unless @database.equal?(local_data_connection)

            require 'legion/extensions/coldstart/local_models/bootstrap_state'
            Legion::Data::Model::Local::Coldstart::BootstrapState.on(database: @database)
          end

          def save(state)
            row = {
              started_at_i:      state[:started_at]&.to_i,
              observation_count: state[:observation_count],
              firmware_loaded:   state[:firmware_loaded],
              calibration_state: state[:calibration_state].to_s
            }
            states.insert_conflict(target: :id, update: row).insert(row.merge(id: 1))
            state
          end

          def read_state
            if @database.nil?
              raise Sequel::DatabaseError, 'local connection changed' if local_data_connected?

              return @lock.synchronize { @memory }
            end

            row = states.first(id: 1)
            return EMPTY_STATE unless row

            unless row[:observation_count].is_a?(Integer) && row[:observation_count] >= 0 &&
                   (row[:started_at_i].nil? || row[:started_at_i].is_a?(Integer)) &&
                   %w[not_started imprinting consolidating calibrated].include?(row[:calibration_state])
              raise Sequel::DatabaseError, 'invalid installation state'
            end

            {
              started_at:        row[:started_at_i] ? Time.at(row[:started_at_i]).utc : nil,
              observation_count: row[:observation_count],
              firmware_loaded:   [true, 1].include?(row[:firmware_loaded]),
              calibration_state: row[:calibration_state].to_sym
            }
          end
        end
      end
    end
  end
end
