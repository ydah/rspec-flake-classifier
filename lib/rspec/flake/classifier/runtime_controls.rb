# frozen_string_literal: true

module RSpec
  module FlakeClassifier
    module RuntimeControls
      module_function

      def activate!
        freeze_time if ENV["RSPEC_FLAKE_TIME_NOW"]
        block_network if ENV["RSPEC_FLAKE_BLOCK_NETWORK"] == "1"
      end

      def freeze_time
        timestamp = Integer(ENV.fetch("RSPEC_FLAKE_TIME_NOW"))
        return if Time.singleton_class.method_defined?(:flake_classifier_original_now)

        Time.singleton_class.class_eval do
          alias_method :flake_classifier_original_now, :now

          define_method(:now) do
            at(timestamp).getlocal
          end
        end
      rescue ArgumentError
        nil
      end

      def block_network
        block_webmock
        require "socket"
        patch_tcp_socket
      rescue LoadError
        nil
      end

      def block_webmock
        require "webmock"
        return unless defined?(::WebMock) && ::WebMock.respond_to?(:disable_net_connect!)

        ::WebMock.disable_net_connect!
      rescue LoadError
        nil
      end

      def patch_tcp_socket
        return if TCPSocket.singleton_class.method_defined?(:flake_classifier_original_open)

        TCPSocket.singleton_class.class_eval do
          alias_method :flake_classifier_original_open, :open
          alias_method :flake_classifier_original_new, :new

          define_method(:open) do |*|
            raise IOError, "network disabled by rspec-flake-classifier"
          end

          define_method(:new) do |*|
            raise IOError, "network disabled by rspec-flake-classifier"
          end
        end
      end
    end
  end
end
