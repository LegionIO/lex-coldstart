# frozen_string_literal: true

require 'legion/extensions/coldstart/version'
require 'legion/extensions/coldstart/settings'
require 'legion/extensions/coldstart/helpers/imprint'
require 'legion/extensions/coldstart/helpers/reference'
require 'legion/extensions/coldstart/helpers/bootstrap'
require 'legion/extensions/coldstart/helpers/claude_parser'
require 'legion/extensions/coldstart/runners/coldstart'
require 'legion/extensions/coldstart/ingest'
require 'legion/extensions/coldstart/compat'

module Legion
  module Extensions
    module Coldstart
      extend Legion::Extensions::Core if Legion::Extensions.const_defined? :Core, false

      # Retain the historical require without registering the local reader as a job.
      def self.runner_files(**)
        super().reject { |path| File.basename(path) == 'ingest.rb' }
      end

      def self.remote_invocable?(**) = false
      def self.mcp_tools?(**) = false
      def self.mcp_tools_deferred?(**) = false
    end
  end
end
