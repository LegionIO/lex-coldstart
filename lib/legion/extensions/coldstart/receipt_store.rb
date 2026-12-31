# frozen_string_literal: true

module Legion
  module Extensions
    module Coldstart
      class ReceiptStore
        def initialize(database:, **)
          @database = database
        end

        def record(event_id:, **)
          receipts = Legion::Data::Model::Local::Coldstart::Receipt.on(database: @database)
          return false if receipts.first(event_id: event_id)

          receipts.insert(event_id: event_id)
          true
        end
      end
    end
  end
end
