# frozen_string_literal: true

require 'legion/extensions/coldstart/runners/coldstart'

module Legion
  module Extensions
    module Coldstart
      class Client
        include Legion::Extensions::Coldstart::Runners::Coldstart
      end
    end
  end
end
