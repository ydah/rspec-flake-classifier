# frozen_string_literal: true

require_relative "lib/rspec/flake/classifier/version"

Gem::Specification.new do |spec|
  spec.name = "rspec-flake-classifier"
  spec.version = Rspec::Flake::Classifier::VERSION
  spec.authors = ["Yudai Takada"]
  spec.email = ["t.yudai92@gmail.com"]

  spec.summary = "Detect, record, and classify flaky RSpec failures."
  spec.description = "RSpec flake classifier records normalized failure signatures, reruns failing examples in isolated processes, and assigns flaky-test cause labels."
  spec.homepage = "https://github.com/ydah/rspec-flake-classifier"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.2.0"
  spec.metadata["allowed_push_host"] = "https://rubygems.org"
  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = spec.homepage

  spec.metadata["rubygems_mfa_required"] = "true"

  gemspec = File.basename(__FILE__)
  tracked_files = IO.popen(%w[git ls-files -z], chdir: __dir__, err: IO::NULL) do |ls|
    ls.readlines("\x0", chomp: true).reject do |f|
      (f == gemspec) ||
        f.start_with?(*%w[bin/ Gemfile .gitignore .rspec spec/ .github/])
    end
  end
  package_files = Dir.chdir(__dir__) do
    Dir.glob("{exe,lib,sig}/**/*").select { |path| File.file?(path) }
  end
  spec.files = (tracked_files + package_files).uniq
  spec.bindir = "exe"
  spec.executables = spec.files.grep(%r{\Aexe/}) { |f| File.basename(f) }
  spec.require_paths = ["lib"]

  spec.add_dependency "rspec-core", ">= 3.10", "< 4.0"
  spec.add_dependency "rspec-covers", ">= 0.1.0", "< 1.0"
  spec.add_dependency "rspec-hermetic", ">= 0.1.0", "< 1.0"
end
