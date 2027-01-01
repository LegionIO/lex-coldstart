# frozen_string_literal: true

require 'legion/extensions/coldstart/local_models/bootstrap_state'

module Legion
  module Data
    module Model
      module Local
        module Coldstart
          class Receipt < local_data_model(:coldstart_receipts)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local

            def self.record(event_id:, **)
              rows = on.insert_conflict(target: :event_id).returning(:event_id).insert(event_id: event_id)
              recorded = rows == [{ event_id: event_id }]
              raise Sequel::DatabaseError, 'receipt insert outcome unavailable' unless recorded || rows == []

              log.debug "action=record_coldstart_receipt recorded=#{recorded}"
              recorded
            end
          end
        end
      end
    end
  end
end
