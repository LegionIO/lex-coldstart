# frozen_string_literal: true

require 'legion/data/helper'
require 'legion/data/local'
require 'legion/logging/helper'
require 'legion/settings/helper'

module Legion
  module Extensions
    module Coldstart
      module Helpers
        # Memory owns each write. The explicit local invocation owns its batch.
        class LocalImport
          include Legion::Data::Helper
          include Legion::Logging::Helper
          include Legion::Settings::Helper

          class Rejected < StandardError
            attr_reader :reason

            def initialize(reason:, **)
              @reason = reason
              super(reason.to_s)
            end
          end

          def commit(traces:, agent_id: nil, **)
            @opened_connection = nil
            prepare_scope(agent_id: agent_id)
            prepare_connection
            write_batch(traces: traces)
          rescue Rejected => e
            handle_exception(e, level: :warn, operation: :coldstart_local_import)
            failure(reason: e.reason)
          rescue LoadError => e
            handle_exception(e, level: :warn, operation: :coldstart_local_import)
            failure(reason: :memory_unavailable)
          rescue Sequel::Error, IOError, SystemCallError => e
            handle_exception(e, level: :warn, operation: :coldstart_local_import)
            failure(reason: :local_store_unavailable)
          ensure
            close_owned_connection
          end

          private

          def prepare_scope(agent_id:)
            @configured_scope = agent_id.nil?
            gem 'lex-agentic-memory', '>= 0.2.27'
            require 'legion/extensions/agentic/memory/settings'
            require 'legion/extensions/agentic/memory/trace/helpers/trace_scope'
            selected = agent_id.nil? ? Legion::Extensions::Agentic::Memory.settings[:agent_id] : agent_id
            scope = Legion::Extensions::Agentic::Memory::Trace::Helpers::TraceScope.new(agent_id: selected)
            raise Rejected.new(reason: :invalid_scope) unless scope.valid?
            raise Rejected.new(reason: :disabled) unless settings[:enabled].equal?(true)

            @agent_id = scope.agent_id
            @link_limit = settings[:ingest][:coactivation_limit]
            return if @link_limit.is_a?(Integer) && @link_limit.between?(0, Legion::Extensions::Coldstart::MAX_LINKED_TRACES_PER_SECTION)

            raise ArgumentError, 'extensions.coldstart.ingest.coactivation_limit must be an integer in 0..10'
          end

          def prepare_connection
            existing = local_data_connection
            raise Rejected.new(reason: :transaction_in_progress) if existing&.in_transaction?

            # Native registration migrates immediately on an open handle.
            # Do not prepare an uninitialized caller-owned connection here.
            registrations = Legion::Data::Local.registered_migrations
            if existing && (!local_data_connected? || !registrations.key?(:memory) || !registrations.key?(:coldstart))
              raise Rejected.new(reason: :local_store_unavailable)
            end

            require 'legion/extensions/coldstart/helpers/bootstrap'
            require 'legion/extensions/agentic/memory/trace/client'
            unless existing
              Legion::Data::Local.setup
              @opened_connection = local_data_connection
            end
            @database = Legion::Extensions::Agentic::Memory::Trace.local_database
            raise Rejected.new(reason: :local_store_unavailable) unless @database
            raise Rejected.new(reason: :transaction_in_progress) if @database.in_transaction?
          end

          def close_owned_connection
            return if @opened_connection.nil?
            return unless @opened_connection.equal?(local_data_connection)

            Legion::Data::Local.shutdown
          end

          def write_batch(traces:)
            @stored = []
            @pairs = []
            @entered = @body_completed = @committed = @rolled_back = @binding_changed = false
            @database.transaction(mode: :immediate) do
              @entered = true
              @database.after_commit { @committed = true }
              @database.after_rollback { @rolled_back = true }
              current_context!
              client = Legion::Extensions::Agentic::Memory::Trace::Client.new
              imprint = Legion::Extensions::Coldstart::Helpers::Bootstrap.instance.imprint_active?
              write_candidates(client: client, traces: traces, imprint: imprint)
              link_candidates(client: client, traces: traces)
              verify_batch(traces: traces)
              current_context!
              @body_completed = true
            end
            raise Rejected.new(reason: :commit_unknown) unless @committed

            log.info "action=local_import committed=true traces=#{@stored.size} links=#{@pairs.size}"
            { success: true, committed: true, agent_id: @agent_id, traces_stored: @stored.size, links_recorded: @pairs.size, traces: @stored }
          rescue Rejected, Sequel::Error, IOError, SystemCallError => e
            handle_exception(e, level: :warn, operation: :coldstart_local_import)
            return failure(reason: :post_commit_failed).merge(committed: true, traces_stored: @stored.size, links_recorded: @pairs.size) if @committed
            if @binding_changed || @body_completed || (@entered && !@rolled_back)
              return failure(reason: :commit_unknown).merge(committed: nil, traces_stored: nil,
                                                            links_recorded: nil)
            end

            failure(reason: e.is_a?(Rejected) ? e.reason : :persistence_failed)
          end

          def write_candidates(client:, traces:, imprint:)
            traces.each do |candidate|
              current_context!
              result = client.store_trace(
                agent_id: @agent_id, identity: nil, type: candidate[:trace_type], content_payload: candidate[:content_payload],
                domain_tags: candidate[:domain_tags], origin: :imprint, confidence: candidate[:confidence], imprint_active: imprint,
                emotional_valence: candidate[:emotional_valence], emotional_intensity: candidate[:emotional_intensity]
              )
              current_context!
              raise Rejected.new(reason: result[:reason] || :persistence_failed) unless result[:success] && result[:trace_id]

              @stored << result
            end
          end

          def link_candidates(client:, traces:)
            groups = traces.each_with_index.group_by { |candidate, _index| candidate.values_at(:source_file, :heading_slug) }
            groups.each_value do |entries|
              entries.first(@link_limit).map { |_candidate, index| @stored.fetch(index)[:trace_id] }.combination(2) do |left, right|
                current_context!
                result = client.hebbian_link(agent_id: @agent_id, identity: nil, trace_id_a: left, trace_id_b: right)
                current_context!
                raise Rejected.new(reason: result[:reason] || :persistence_failed) unless result[:success] && result[:linked]

                @pairs << [left, right]
              end
            end
          end

          def verify_batch(traces:)
            ids = @stored.map { |result| result[:trace_id] }
            raise Rejected.new(reason: :persistence_failed) unless ids.uniq.size == traces.size

            view = Legion::Extensions::Agentic::Memory::Trace::Helpers::Store.new(
              partition_id: @agent_id, selection: { trace_ids: ids, links: true }
            )
            raise Rejected.new(reason: :storage_changed) unless view.bound_to?(database: @database)

            traces.each_with_index do |candidate, index|
              row = view.trace(trace_id: ids.fetch(index))
              unless row && row[:content_payload] == candidate[:content_payload] && row[:origin] == :imprint && row[:partition_id] == @agent_id
                raise Rejected.new(reason: :persistence_failed)
              end
            end
            @pairs.each do |left, right|
              next if view.associations.dig(left, right) == 1 && view.associations.dig(right, left) == 1

              raise Rejected.new(reason: :persistence_failed)
            end
          end

          def current_context!
            unless @database.equal?(Legion::Extensions::Agentic::Memory::Trace.local_database)
              @binding_changed = true
              raise Rejected.new(reason: :storage_changed)
            end
            return unless @configured_scope

            current = Legion::Extensions::Agentic::Memory::Trace::Helpers::TraceScope.new(
              agent_id: Legion::Extensions::Agentic::Memory.settings[:agent_id]
            )
            raise Rejected.new(reason: :scope_changed) unless current.valid? && current.agent_id == @agent_id
          end

          def failure(reason:)
            log.warn "action=local_import status=failed reason=#{reason}"
            { success: false, committed: false, error: reason, traces_stored: 0, links_recorded: 0, traces: [] }
          end
        end
      end
    end
  end
end
