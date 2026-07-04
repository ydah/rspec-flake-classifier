# frozen_string_literal: true

module RSpec
  module FlakeClassifier
    VERSION = "0.1.0"
  end
end

module Rspec
  module Flake
    Classifier = ::RSpec::FlakeClassifier unless const_defined?(:Classifier, false)
  end
end
