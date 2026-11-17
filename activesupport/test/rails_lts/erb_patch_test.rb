require 'abstract_unit'

class ErbPatchTest < ActiveSupport::TestCase
  # Marshal.dump of a real DeprecatedInstanceVariableProxy would already call its target, so we
  # dump this stand-in and swap in the real class name, like an attacker crafting a payload would.
  class ProxyStandIn
    def initialize(instance, method)
      @instance = instance
      @method = method
      @var = "@#{method}"
    end
  end

  def marshal_symbol(name)
    Marshal.dump(name.to_sym)[2..-1]
  end

  def forged_erb
    erb = ERB.allocate
    erb.instance_variable_set(:@src, '$erb_gadget_executed = true; "pwned"')
    erb.instance_variable_set(:@_init, ProxyStandIn.new(ERB, :singleton_class))
    payload = Marshal.dump(erb).gsub(marshal_symbol(ProxyStandIn.name)) do
      marshal_symbol(ActiveSupport::Deprecation::DeprecatedInstanceVariableProxy.name)
    end
    Marshal.load(payload)
  end

  # The gadget: Marshal.load(payload).to_s makes the proxy call `erb.__send__(method_name)`.
  def assert_proxy_send_blocked(method_name)
    erb = ERB.allocate
    erb.instance_variable_set(:@src, '$erb_gadget_executed = true; "pwned"')
    payload = Marshal.dump(ProxyStandIn.new(erb, method_name)).gsub(marshal_symbol(ProxyStandIn.name)) do
      marshal_symbol(ActiveSupport::Deprecation::DeprecatedInstanceVariableProxy.name)
    end
    $erb_gadget_executed = nil
    ActiveSupport::Deprecation.silence do
      begin
        Marshal.load(payload).to_s
      rescue StandardError
      end
    end
    assert_nil $erb_gadget_executed, "ERB##{method_name} ran @src of an uninitialized ERB"
  end

  def assert_forged_erb_blocked
    $erb_gadget_executed = nil
    ActiveSupport::Deprecation.silence do
      assert_raises(ArgumentError) { yield forged_erb }
    end
    assert_nil $erb_gadget_executed
  end

  test "ERB.new result still works" do
    assert_equal "hello", ERB.new("hello").result
  end

  test "ERB.new def_method still works" do
    mod = Module.new
    ERB.new("hello <%= 1 + 2 %>").def_method(mod, 'render')
    assert_equal "hello 3", Object.new.extend(mod).render
  end

  test "ERB#initialize keeps the keyword parameters of the original" do
    # Ruby < 2.2 has no Method#super_method, but its ERB has no keywords either
    if Method.method_defined?(:super_method)
      keywords = lambda { |method| method.parameters.select { |type, _| type == :key } }
      original = ERB.allocate.method(:initialize)
      original = original.super_method until original.owner == ERB
      assert_equal keywords.call(original), keywords.call(ERB.allocate.method(:initialize))
    end
  end

  # Like tilt, haml or highline
  test "ERB.new accepts the arguments its parameters advertise" do
    initialize = ERB.instance_method(:initialize)
    erb = if initialize.respond_to?(:parameters) && initialize.parameters.assoc(:key)
      ERB.new("<%- 1 -%>\na\n", :trim_mode => "-", :eoutvar => "@buffer")
    else
      ERB.new("<%- 1 -%>\na\n", nil, "-", "@buffer")
    end
    assert_equal "a\n", erb.result
    assert_match(/@buffer/, erb.src)
  end

  test "uninitialized ERB cannot call result (CVE-2026-41316)" do
    erb = ERB.allocate
    erb.instance_variable_set(:@src, '"hello"')
    assert_raises(ArgumentError) { erb.result }
  end

  test "uninitialized ERB cannot call def_method (CVE-2026-41316)" do
    erb = ERB.allocate
    erb.instance_variable_set(:@src, '"hello"')
    assert_raises(ArgumentError) { erb.def_method(Module.new, 'test_method') }
  end

  test "ERB with a forged init marker cannot call result (CVE-2026-41316)" do
    assert_forged_erb_blocked { |erb| erb.result }
  end

  test "ERB with a forged init marker cannot call def_method (CVE-2026-41316)" do
    assert_forged_erb_blocked { |erb| erb.def_method(Module.new, 'test_method') }
  end

  test "uninitialized ERB cannot run code through an unguarded alias (CVE-2026-41316)" do
    [:rails_lts_erb_initialize_without_cve_2026_41316,
     :rails_lts_erb_result_without_cve_2026_41316,
     :rails_lts_erb_def_method_without_cve_2026_41316].each do |method_name|
      assert_proxy_send_blocked(method_name)
    end
  end

  test "uninitialized ERB cannot run code through any of its methods (CVE-2026-41316)" do
    (ERB.public_instance_methods(false) + ERB.private_instance_methods(false)).each do |method_name|
      assert_proxy_send_blocked(method_name)
    end
  end
end
