# frozen_string_literal: true

module RSpec
  module FlakeClassifier
    module Integrations
      module_function

      def coverage_for(example)
        RSpecCovers.coverage_for(example)
      end

      def probe_for(example)
        RSpecHermetic.probe_for(example)
      end

      def tag_ci_execution(example:, signature:, classification:)
        BuildkiteCollector.tag_execution(example: example, signature: signature, classification: classification)
      end

      def constant(name)
        name.to_s.split("::").reduce(Object) do |namespace, const_name|
          return nil unless namespace.const_defined?(const_name, false)

          namespace.const_get(const_name, false)
        end
      rescue NameError
        nil
      end

      def try_require(feature)
        require feature
        true
      rescue LoadError
        false
      end

      def call_first(receivers, methods, *args)
        Array(receivers).compact.each do |receiver|
          Array(methods).each do |method_name|
            next unless receiver.respond_to?(method_name)

            value = receiver.public_send(method_name, *args)
            return value if value
          rescue ArgumentError
            next
          end
        end
        nil
      end

      module RSpecCovers
        module_function

        def coverage_for(example)
          Integrations.try_require("rspec/covers")
          result = reporter_result(example)
          return line_hash(result.executed_locations) if result&.respond_to?(:executed_locations)

          receivers = [
            Integrations.constant("RSpec::Covers"),
            Integrations.constant("RSpec::Covers::Probe"),
            Integrations.constant("RSpec::Covers::Store"),
            Integrations.constant("RSpec::Covers::Coverage"),
            Integrations.constant("Rspec::Covers")
          ]
          Integrations.call_first(
            receivers,
            %i[coverage_for covered_lines_for example_coverage result_for for_example],
            example
          )
        end

        def reporter_result(example)
          covers = Integrations.constant("RSpec::Covers")
          return nil unless covers&.respond_to?(:reporter)
          return nil unless covers.reporter.respond_to?(:results)

          covers.reporter.results.reverse.find do |result|
            result.respond_to?(:id) && result.id == example.id ||
              result.respond_to?(:example) && result.example.equal?(example)
          end
        end

        def line_hash(locations)
          Array(locations).each_with_object(Hash.new { |hash, key| hash[key] = [] }) do |location, result|
            file = location.respond_to?(:file) ? location.file : location[:file]
            line = location.respond_to?(:line) ? location.line : location[:line]
            result[relative_path(file)] << line.to_i if file && line
          end.transform_values { |lines| lines.uniq.sort }
        end

        def relative_path(file)
          path = file.to_s
          return path unless path.start_with?(Dir.pwd)

          path.delete_prefix("#{Dir.pwd}/")
        end
      end

      module RSpecHermetic
        module_function

        def probe_for(example)
          Integrations.try_require("rspec/hermetic")
          record = runner_record(example)
          return normalize_record(record) if record

          receivers = [
            Integrations.constant("RSpec::Hermetic"),
            Integrations.constant("RSpec::Hermetic::Forensic"),
            Integrations.constant("RSpec::Hermetic::Probe"),
            Integrations.constant("Rspec::Hermetic")
          ]
          value = Integrations.call_first(
            receivers,
            %i[evidence_for forensic_for probe_for result_for for_example],
            example
          )
          return normalize_hash(value) if value

          collect_individual(receivers, example)
        end

        def collect_individual(receivers, example)
          {
            resources: Integrations.call_first(receivers, %i[resources_for resource_leaks_for leaks_for], example),
            files: Integrations.call_first(receivers, %i[files_for filesystem_for], example),
            sockets: Integrations.call_first(receivers, %i[sockets_for network_for], example)
          }.compact
        end

        def runner_record(example)
          hermetic = Integrations.constant("RSpec::Hermetic")
          return nil unless hermetic&.respond_to?(:runner)
          return nil unless hermetic.runner&.respond_to?(:records)

          hermetic.runner.records.reverse.find do |record|
            candidate = record[:example] || record["example"]
            candidate.equal?(example) || candidate&.respond_to?(:id) && candidate.id == example.id
          end
        end

        def normalize_record(record)
          changes = Array((record[:changes] || record["changes"])&.changes)
          evidence = changes.map { |change| change_summary(change) }
          {
            resources: evidence_for(changes, /resource|runtime|global|constant|env|random|time|rails/i),
            files: evidence_for(changes, /file|filesystem|tmp|dir/i),
            sockets: evidence_for(changes, /socket|network|tcp|udp|http/i),
            source: evidence.join("\n")
          }.compact
        end

        def evidence_for(changes, pattern)
          changes.select { |change| change.probe.to_s.match?(pattern) || change.key.to_s.match?(pattern) }
                 .map { |change| change_summary(change) }
        end

        def change_summary(change)
          "#{change.probe}:#{change.key} #{stable_value(change.before)} -> #{stable_value(change.after)}"
        end

        def stable_value(value)
          return "<missing>" if missing_value?(value)

          value.inspect
        end

        def missing_value?(value)
          change = Integrations.constant("RSpec::Hermetic::Change")
          change && change.const_defined?(:MISSING) && value.equal?(change.const_get(:MISSING))
        end

        def normalize_hash(value)
          return value.to_h if value.respond_to?(:to_h)

          {
            resources: value.respond_to?(:resources) ? value.resources : nil,
            files: value.respond_to?(:files) ? value.files : nil,
            sockets: value.respond_to?(:sockets) ? value.sockets : nil,
            source: value.respond_to?(:source) ? value.source : nil
          }.compact
        end
      end

      module BuildkiteCollector
        module_function

        def tag_execution(example:, signature:, classification:)
          labels = labels_for(classification)
          tags = {
            "rspec_flake_classifier.flaky" => flaky?(classification, labels).to_s,
            "rspec_flake_classifier.labels" => labels.join(","),
            "rspec_flake_classifier.signature" => signature.digest.to_s
          }
          return if tag_current_execution(tags)

          tag_recorded_trace(example, tags)
        rescue StandardError
          nil
        end

        def tag_current_execution(tags)
          collector = Integrations.constant("Buildkite::TestCollector")
          return false unless collector&.respond_to?(:tag_execution)

          tags.each { |key, value| collector.tag_execution(key, value) }
          true
        rescue StandardError
          false
        end

        def tag_recorded_trace(example, tags)
          trace = buildkite_trace(example)
          return unless trace&.respond_to?(:tags)
          return unless trace.tags.respond_to?(:[]=)

          tags.each { |key, value| trace.tags[key] = value }
        end

        def buildkite_trace(example)
          collector = Integrations.constant("Buildkite::TestCollector")
          uploader = collector&.respond_to?(:uploader) ? collector.uploader : nil
          return nil unless uploader&.respond_to?(:traces)

          uploader.traces[example.id]
        end

        def labels_for(classification)
          hash = classification.respond_to?(:to_h) ? classification.to_h : classification
          Array(hash&.fetch("labels", nil)).map do |label|
            if label.respond_to?(:fetch)
              label.fetch("category", label.fetch(:category, label.to_s)).to_s
            else
              label.to_s
            end
          end
        end

        def flaky?(classification, labels)
          hash = classification.respond_to?(:to_h) ? classification.to_h : classification
          hash&.fetch("status", nil) == "flaky" || labels.any?
        end
      end
    end
  end
end
