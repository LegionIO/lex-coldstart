# frozen_string_literal: true

require 'legion/extensions/coldstart/helpers/imprint'
require 'legion/data/local'
require 'legion/data/helper'

Legion::Data::Local.register_migrations(name: :coldstart, path: File.expand_path('../local_migrations', __dir__))

module Legion
  module Extensions
    module Coldstart
      module Helpers
        class Bootstrap
          include Legion::Data::Helper

          attr_reader :started_at, :observation_count, :firmware_loaded

          @instance_lock = Mutex.new

          class << self
            include Legion::Data::Helper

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
          end

          def initialize(**)
            @lock = Mutex.new
            @started_at = nil
            @observation_count = 0
            @firmware_loaded = false
            @calibration_state = :not_started
            load_from_local
          end

          def begin_imprint(force: false, load_firmware: false, **)
            @lock.synchronize do
              firmware = @firmware_loaded || load_firmware
              return snapshot if @started_at && !force && firmware == @firmware_loaded

              started = force ? Time.now.utc : @started_at || Time.now.utc
              transition(started_at: started, observation_count: force ? 0 : @observation_count, firmware_loaded: firmware)
            end
          end

          def load_firmware(**)
            @lock.synchronize do
              transition(started_at: @started_at, observation_count: @observation_count, firmware_loaded: true)
            end
          end

          def record_observation(**)
            @lock.synchronize do
              transition(started_at: @started_at, observation_count: @observation_count + 1, firmware_loaded: @firmware_loaded)
            end
          end

          def imprint_active?(**)
            progress[:imprint_active]
          end

          def current_multiplier(**)
            progress[:current_multiplier]
          end

          def current_layer(**)
            progress[:current_layer]
          end

          def calibration_state(**)
            progress[:calibration_state]
          end

          def progress(**)
            @lock.synchronize { snapshot }
          end

          private

          def snapshot(started_at: @started_at, observation_count: @observation_count, firmware_loaded: @firmware_loaded)
            state = Legion::Extensions::Coldstart::Helpers::Imprint.window(started_at: started_at, observation_count: observation_count)
            state[:current_layer] = :firmware unless firmware_loaded
            state[:calibration_state] = @calibration_state unless started_at
            state.merge(firmware_loaded: firmware_loaded, observation_count: observation_count)
          end

          # Validate and persist before publishing the new count to other callers.
          def transition(started_at:, observation_count:, firmware_loaded:)
            state = snapshot(started_at: started_at, observation_count: observation_count, firmware_loaded: firmware_loaded)
            save_to_local(started_at: started_at, state: state)
            @started_at = started_at
            @observation_count = observation_count
            @firmware_loaded = firmware_loaded
            @calibration_state = state[:calibration_state]
            state
          end

          def save_to_local(started_at:, state:)
            return unless local_data_connected?

            require 'legion/extensions/coldstart/local_models/bootstrap_state'
            row = {
              started_at_i:      started_at&.to_i,
              observation_count: state[:observation_count],
              firmware_loaded:   state[:firmware_loaded],
              calibration_state: state[:calibration_state].to_s
            }
            Legion::Data::Model::Local::Coldstart::BootstrapState.on(database: local_data_connection)
                                                                 .insert_conflict(target: :id, update: row).insert(row.merge(id: 1))
          end

          def load_from_local
            return unless local_data_connected?

            require 'legion/extensions/coldstart/local_models/bootstrap_state'
            row = Legion::Data::Model::Local::Coldstart::BootstrapState.on(database: local_data_connection).first(id: 1)
            return unless row

            @started_at        = row[:started_at_i] ? Time.at(row[:started_at_i]).utc : nil
            @observation_count = row[:observation_count].to_i
            @firmware_loaded   = [true, 1].include?(row[:firmware_loaded])
            @calibration_state = row[:calibration_state].to_sym
          end
        end
      end
    end
  end
end
