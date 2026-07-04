# frozen_string_literal: true

require "json"
require "optparse"
require_relative "../classifier"

module RSpec
  module FlakeClassifier
    class CLI
      def initialize(argv, stdout: $stdout, stderr: $stderr)
        @argv = argv.dup
        @stdout = stdout
        @stderr = stderr
        @options = { store: Configuration::DEFAULT_STORE, format: "text" }
      end

      def run
        command = argv.shift
        return usage(1) unless command

        case command
        when "investigate" then investigate
        when "classify" then classify
        when "features" then features
        when "predict" then predict
        when "train" then train
        when "evaluate" then evaluate
        when "sensitivity" then sensitivity
        when "report" then report
        else
          stderr.puts("Unknown command: #{command}")
          usage(1)
        end
      rescue OptionParser::ParseError, Error => e
        stderr.puts(e.message)
        1
      end

      private

      attr_reader :argv, :stdout, :stderr, :options

      def investigate
        parser = OptionParser.new do |parser|
          parser.banner = "Usage: rspec-flake investigate EXAMPLE_ID [options]"
          parser.on("--seed SEED", Integer) { |value| options[:seed] = value }
          parser.on("--attempts N", Integer) { |value| options[:attempts] = value }
          parser.on("--prior EXAMPLE_ID") { |value| (options[:prior_examples] ||= []) << value }
          parser.on("--prior-file PATH") { |value| options[:prior_file] = value }
          parser.on("--store PATH") { |value| options[:store] = value }
          parser.on("--json") { options[:format] = "json" }
        end
        parser.parse!(argv)
        example_id = argv.shift || raise(Error, "EXAMPLE_ID is required")

        configuration.store = options[:store]
        configuration.same_order_runs = options[:attempts] if options[:attempts]
        result = RSpec::FlakeClassifier.investigate(
          example_id,
          seed: options[:seed],
          prior_examples: prior_examples
        )
        write_result(result.to_h)
        0
      end

      def classify
        parser = OptionParser.new do |parser|
          parser.banner = "Usage: rspec-flake classify [MESSAGE] [options]"
          parser.on("--from-store") { options[:from_store] = true }
          parser.on("--store PATH") { |value| options[:store] = value }
          parser.on("--json") { options[:format] = "json" }
        end
        parser.parse!(argv)

        if options[:from_store]
          classify_store
        else
          message = argv.join(" ")
          raise Error, "MESSAGE is required unless --from-store is used" if message.empty?

          write_result(RSpec::FlakeClassifier.classify(message: message).to_h)
        end
        0
      end

      def classify_store
        store = Store::JSONLStore.new(options[:store])
        entries = store.entries.map do |entry|
          result = RSpec::FlakeClassifier.classify(message: entry.fetch("normalized", ""))
          store.update_classification(
            entry.fetch("digest"),
            classification: result,
            metadata: { classified_by: "rspec-flake classify" }
          )
        end
        write_result("entries" => entries)
      end

      def report
        parser = OptionParser.new do |parser|
          parser.banner = "Usage: rspec-flake report [options]"
          parser.on("--store PATH") { |value| options[:store] = value }
          parser.on("--json") { options[:format] = "json" }
        end
        parser.parse!(argv)
        entries = Store::JSONLStore.new(options[:store]).entries
        write_result(report_hash(entries))
        0
      end

      def features
        parser = OptionParser.new do |parser|
          parser.banner = "Usage: rspec-flake features FILE [options]"
          parser.on("--duration SECONDS", Float) { |value| options[:duration] = value }
          parser.on("--json") { options[:format] = "json" }
        end
        parser.parse!(argv)
        file = argv.shift || raise(Error, "FILE is required")
        write_result(RSpec::FlakeClassifier::Features.new.extract(file: file, duration: options[:duration]))
        0
      end

      def sensitivity
        parser = OptionParser.new do |parser|
          parser.banner = "Usage: rspec-flake sensitivity EXAMPLE_ID [options]"
          parser.on("--seed SEED", Integer) { |value| options[:seed] = value }
          parser.on("--factor FACTOR") { |value| (options[:factors] ||= []) << value.to_sym }
          parser.on("--json") { options[:format] = "json" }
        end
        parser.parse!(argv)
        example_id = argv.shift || raise(Error, "EXAMPLE_ID is required")
        factors = options[:factors] || configuration.sensitivity_factors
        write_result(RSpec::FlakeClassifier.sensitivity(example_id, factors: factors, seed: options[:seed]).to_h)
        0
      end

      def predict
        parser = OptionParser.new do |parser|
          parser.banner = "Usage: rspec-flake predict FILE... [options]"
          parser.on("--weights PATH") { |value| options[:weights] = value }
          parser.on("--json") { options[:format] = "json" }
        end
        parser.parse!(argv)
        raise Error, "at least one FILE is required" if argv.empty?

        extractor = RSpec::FlakeClassifier::Features.new
        features = argv.map { |file| extractor.extract(file: file) }
        write_result("predictions" => predictor.rank(features))
        0
      end

      def train
        parser = OptionParser.new do |parser|
          parser.banner = "Usage: rspec-flake train FEATURES_JSON_OR_JSONL [options]"
          parser.on("--out PATH") { |value| options[:out] = value }
          parser.on("--json") { options[:format] = "json" }
        end
        parser.parse!(argv)
        file = argv.shift || raise(Error, "FEATURES_JSON_OR_JSONL is required")
        model = RSpec::FlakeClassifier::Predictor.train(read_records(file))
        File.write(options[:out], JSON.pretty_generate(model.to_h)) if options[:out]
        write_result(model.to_h)
        0
      end

      def evaluate
        parser = OptionParser.new do |parser|
          parser.banner = "Usage: rspec-flake evaluate [options]"
          parser.on("--predictions PATH") { |value| options[:predictions] = value }
          parser.on("--ground-truth PATH") { |value| options[:ground_truth] = value }
          parser.on("--deflaker PATH") { |value| options[:deflaker_records] = value }
          parser.on("--signatures PATH") { |value| options[:signature_records] = value }
          parser.on("--idflakies PATH") { |value| options[:idflakies_records] = value }
          parser.on("--json") { options[:format] = "json" }
        end
        parser.parse!(argv)
        result = evaluation_result
        raise Error, "no evaluation inputs provided" if result.empty?

        write_result(result)
        0
      end

      def report_hash(entries)
        labels = Hash.new(0)
        entries.each do |entry|
          Array(entry["labels"]).each { |label| labels[label] += entry.fetch("occurrences", 1).to_i }
        end

        {
          "total_signatures" => entries.length,
          "total_occurrences" => entries.sum { |entry| entry.fetch("occurrences", 1).to_i },
          "labels" => labels.sort.to_h,
          "entries" => entries
        }
      end

      def write_result(hash)
        if options[:format] == "json"
          stdout.puts(JSON.pretty_generate(hash))
        else
          stdout.puts(render_text(hash))
        end
      end

      def render_text(hash)
        return render_entries(hash.fetch("entries")) if hash.key?("entries")

        hash.map { |key, value| "#{key}: #{value.inspect}" }.join("\n")
      end

      def render_entries(entries)
        return "No flake signatures recorded." if entries.empty?

        entries.map do |entry|
          labels = Array(entry["labels"]).join(", ")
          "#{entry["digest"]} occurrences=#{entry["occurrences"]} labels=#{labels}"
        end.join("\n")
      end

      def usage(code)
        stdout.puts(<<~TEXT)
          Usage:
            rspec-flake investigate EXAMPLE_ID [--seed SEED] [--attempts N] [--json]
            rspec-flake classify MESSAGE [--json]
            rspec-flake classify --from-store [--store PATH] [--json]
            rspec-flake features FILE [--duration SECONDS] [--json]
            rspec-flake predict FILE... [--weights PATH] [--json]
            rspec-flake train FEATURES_JSON_OR_JSONL [--out PATH] [--json]
            rspec-flake evaluate [--predictions PATH --ground-truth PATH] [--deflaker PATH] [--signatures PATH] [--idflakies PATH] [--json]
            rspec-flake sensitivity EXAMPLE_ID [--seed SEED] [--factor FACTOR] [--json]
            rspec-flake report [--store PATH] [--json]
        TEXT
        code
      end

      def prior_examples
        Array(options[:prior_examples]) + prior_examples_from_file
      end

      def prior_examples_from_file
        return [] unless options[:prior_file]

        File.readlines(options[:prior_file], chomp: true).map(&:strip).reject(&:empty?)
      end

      def configuration
        RSpec::FlakeClassifier.configuration
      end

      def predictor
        return RSpec::FlakeClassifier::Predictor.load(options[:weights]) if options[:weights]

        RSpec::FlakeClassifier::Predictor.new
      end

      def evaluation_result
        evaluator = RSpec::FlakeClassifier::Evaluation.new
        result = {}
        if options[:predictions] && options[:ground_truth]
          result["classification"] = evaluator.classification(
            predictions: read_records(options[:predictions]),
            ground_truth: read_records(options[:ground_truth])
          )
        end
        result["deflaker"] = evaluator.deflaker(records: read_records(options[:deflaker_records])) if options[:deflaker_records]
        result["signatures"] = evaluator.signatures(records: read_records(options[:signature_records])) if options[:signature_records]
        result["idflakies"] = evaluator.idflakies(records: read_records(options[:idflakies_records])) if options[:idflakies_records]
        result
      end

      def read_records(path)
        content = File.read(path)
        stripped = content.strip
        return [] if stripped.empty?

        parsed = json_records(stripped)
        return parsed if parsed

        stripped.each_line.map { |line| JSON.parse(line) }
      end

      def json_records(content)
        parsed = JSON.parse(content)
        return parsed if parsed.is_a?(Array)
        return parsed.fetch("entries") if parsed.key?("entries")
        return parsed.fetch("predictions") if parsed.key?("predictions")
        return parsed.fetch("records") if parsed.key?("records")
        return parsed.fetch("features") if parsed.key?("features")

        [parsed]
      rescue JSON::ParserError
        nil
      end
    end
  end
end
