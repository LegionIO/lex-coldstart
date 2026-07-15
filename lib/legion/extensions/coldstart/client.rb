# frozen_string_literal: true

require 'legion/extensions/coldstart/helpers/imprint'
require 'legion/extensions/coldstart/helpers/bootstrap'
require 'legion/extensions/coldstart/runners/coldstart'

module Legion
  module Extensions
    module Coldstart
      class Client
        include Runners::Coldstart

        private

        def bootstrap
          Helpers::Bootstrap.instance
        end
      end
    end
  end
end
