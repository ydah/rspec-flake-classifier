# frozen_string_literal: true

module RSpec
  module FlakeClassifier
    class Evaluation
      def classification(predictions:, ground_truth:)
        expected = index_by_id(ground_truth)
        rows = Array(predictions).filter_map do |prediction|
          id = record_id(prediction)
          truth = Array(expected[id])
          next if id.nil? || truth.empty?

          predicted = labels_for(prediction)
          {
            "id" => id,
            "truth" => truth,
            "predicted" => predicted,
            "top1" => truth.include?(predicted.first),
            "top2" => !(truth & predicted.first(2)).empty?
          }
        end
        metric_hash(rows)
      end

      def deflaker(records:)
        flaky = Array(records).select { |record| flaky?(record) }
        captured = flaky.select { |record| deflaker_suspected?(record) }
        {
          "flaky_count" => flaky.length,
          "captured_count" => captured.length,
          "recall" => ratio(captured.length, flaky.length)
        }
      end

      def signatures(records:)
        flaky = Array(records).select { |record| flaky?(record) }
        signed = flaky.select { |record| signature_for(record) }
        collision_groups = signed.group_by { |record| signature_for(record) }.values.count do |group|
          group.flat_map { |record| labels_for(record) }.uniq.length > 1
        end
        {
          "flaky_count" => flaky.length,
          "signed_count" => signed.length,
          "capture_rate" => ratio(signed.length, flaky.length),
          "collision_groups" => collision_groups
        }
      end

      def idflakies(records:)
        counts = Hash.new(0)
        Array(records).each do |record|
          order_type = record["order_type"] || record[:order_type] || record.dig("investigation", "order_type")
          counts[order_type || "unknown"] += 1
        end
        total = counts.values.sum
        {
          "total" => total,
          "counts" => counts.sort.to_h,
          "od_ratio" => ratio(counts["od"], total),
          "nod_ratio" => ratio(counts["nod"], total)
        }
      end

      private

      def index_by_id(records)
        Array(records).each_with_object({}) do |record, result|
          id = record_id(record)
          result[id] = labels_for(record) if id
        end
      end

      def metric_hash(rows)
        {
          "total" => rows.length,
          "top1_accuracy" => ratio(rows.count { |row| row.fetch("top1") }, rows.length),
          "top2_accuracy" => ratio(rows.count { |row| row.fetch("top2") }, rows.length),
          "rows" => rows
        }
      end

      def record_id(record)
        record["id"] || record[:id] || record["example_id"] || record[:example_id] ||
          record["file"] || record[:file]
      end

      def labels_for(record)
        labels = record["labels"] || record[:labels] ||
                 record.dig("classification", "labels") ||
                 record["categories"] || record[:categories] ||
                 record["truth"] || record[:truth] ||
                 record["label"] || record[:label]
        Array(labels).map { |label| label_category(label) }.reject(&:empty?)
      end

      def label_category(label)
        return label.fetch("category", label.fetch(:category, label.to_s)) if label.respond_to?(:fetch)

        label.to_s
      end

      def flaky?(record)
        return true if record["flaky"] == true || record[:flaky] == true
        return true if record["status"].to_s == "flaky" || record[:status].to_s == "flaky"
        return true if record.dig("classification", "status").to_s == "flaky"

        labels_for(record).any? { |label| label.include?("flaky") || label == "network" || label == "time" }
      end

      def deflaker_suspected?(record)
        labels_for(record).include?("suspected_flaky_deflaker") ||
          record.dig("metadata", "deflaker", "suspected") == true ||
          record.dig("deflaker", "suspected") == true
      end

      def signature_for(record)
        record["signature"] || record[:signature] || record["digest"] || record[:digest]
      end

      def ratio(numerator, denominator)
        return 0.0 if denominator.to_i.zero?

        (numerator.to_f / denominator).round(4)
      end
    end
  end
end
