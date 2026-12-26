# frozen_string_literal: true

require 'legion/extensions/coldstart/local_models/bootstrap_state'

module Legion
  module Data
    module Model
      module Local
        module Coldstart
          class Receipt < Sequel::Model(local_data_connection).Model(:coldstart_receipts)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local
          end
        end
      end
    end
  end
end
