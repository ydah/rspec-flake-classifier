# frozen_string_literal: true

module RSpec
  module FlakeClassifier
    module Classify
      Context = Struct.new(
        :message,
        :backtrace,
        :source,
        :duration_samples,
        :order_dependent,
        :single_run_passed,
        :resources,
        :files,
        :sockets,
        :metadata,
        keyword_init: true
      ) do
        def text
          [message, *Array(backtrace), source].compact.join("\n")
        end

        def durations
          Array(duration_samples).map(&:to_f)
        end

        def resource_list
          Array(resources)
        end

        def file_list
          Array(files)
        end

        def socket_list
          Array(sockets)
        end
      end
    end
  end
end
