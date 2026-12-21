# frozen_string_literal: true

require 'legion/data/local'
require 'legion/data/helper'

module Legion
  module Data
    module Model
      module Local
        module Coldstart
          extend Legion::Data::Helper

          class BootstrapState < Sequel::Model(local_data_connection).Model(:bootstrap_state)
            include Legion::Logging::Helper
            extend Legion::Data::Model::Local
          end
        end
      end
    end
  end
end
