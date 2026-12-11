require "rbconfig"
require_relative "test_helper"
require_relative "../break_check/profile"

# The ExUnit profile, running fake_tests.rb in place of `mix test`, and with
# `server`, fake_server.rb as its test server.
module FakeProfile
  FAKE = File.expand_path("fake_tests.rb", __dir__)
  FAKE_SERVER = File.expand_path("fake_server.rb", __dir__)

  def self.fields(server: false, timeout: 10, start_timeout: 5)
    fields = RepoHelper::EXUNIT.except("env").merge("command" => [RbConfig.ruby, FAKE, "{files}"], "timeout" => timeout)
    return fields unless server

    fields.merge("server" => {"command" => [RbConfig.ruby, FAKE_SERVER], "start_timeout" => start_timeout})
  end

  def self.call(server: false, timeout: 10, start_timeout: 5) = BreakCheck::Profiles.build("fake", fields(server:, timeout:, start_timeout:), partition: nil)
end
