# frozen_string_literal: true

require 'legion/data/local'
require 'legion/data/helper'

module Legion
  module Data
    module Model
      module Local
        module Coldstart
          extend Legion::Data::Helper

          class BootstrapState < local_data_model(:bootstrap_state)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local

            def self.read_state(**)
              row = on.first(id: 1)
              log.debug "action=read_bootstrap_state found=#{!row.nil?}"
              return unless row

              decode(row: row)
            end

            def self.decode(row:, **)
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

            def self.values_for(state:, **)
              {
                started_at_i:      state[:started_at]&.to_i,
                observation_count: state[:observation_count],
                firmware_loaded:   state[:firmware_loaded],
                calibration_state: state[:calibration_state].to_s
              }
            end

            def self.write_state(state:, expected: nil, **)
              values = values_for(state: state)
              rows = if expected
                       on.where(values_for(state: expected).merge(id: 1)).returning.update(values)
                     else
                       on.insert_conflict(target: :id).returning.insert(values.merge(id: 1))
                     end
              raise Sequel::DatabaseError, 'installation state write incomplete' unless rows.is_a?(Array) && rows.one?

              stored = decode(row: rows.first)
              log.debug "action=write_bootstrap_state observations=#{state[:observation_count]}"
              stored
            end

            # One native arithmetic update acknowledges this increment only.
            # A receipt is independently durable and must never be retried here.
            def self.increment_observation(baseline:, total:, **)
              count = Sequel[:observation_count] + 1
              phase = Sequel.case({ { started_at_i: nil } => 'not_started', count < baseline => 'imprinting',
                                    count < total => 'consolidating' }, 'calibrated')
              rows = on.where(id: 1).returning.update(observation_count: count, calibration_state: phase)
              raise Sequel::DatabaseError, 'installation count update incomplete' unless rows.is_a?(Array) && rows.one?

              state = decode(row: rows.first)
              log.debug "action=increment_installation_count observations=#{state[:observation_count]}"
              state
            end
          end
        end
      end
    end
  end
end
