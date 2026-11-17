require 'erb'

class ERB

  # CVE-2026-41316: def_method/def_module/def_class bypass @_init deserialization guard
  # https://www.ruby-lang.org/en/news/2026/04/21/erb-cve-2026-41316/
  #
  # Only erb >= 6.0.6 checks @_init without calling a method on it. Older guards
  # (`@_init.equal?(...)`) can be fooled by a Marshal-loaded proxy as @_init, so
  # we stack our guard on top of them.
  rails_lts_erb_patched = ERB.const_defined?(:VERSION) &&
    Gem::Requirement.new('>= 6.0.6').satisfied_by?(Gem::Version.new(ERB.const_get(:VERSION)))

  unless rails_lts_erb_patched
    if RUBY_VERSION >= '2.0'
      # Rails LTS: gems like tilt, haml or highline check
      # `ERB.instance_method(:initialize).parameters` for keywords and otherwise fall back to
      # positional arguments, which erb >= 6 rejects. So our initialize must keep ERB's keywords.
      rails_lts_erb_keywords = ERB.instance_method(:initialize).parameters.
        select { |type, _| type == :key }.map { |_, name| name }

      # We should not use `alias_method` here, since if mixed with
      # `prepend` that creates an infinite loop.
      prepend(Module.new do
        # Same keywords and defaults as ERB#initialize in erb 2.2 to 6.0.5.
        if rails_lts_erb_keywords == [:trim_mode, :eoutvar]
          # A string, so that Ruby 1.8 does not parse the keyword arguments.
          module_eval <<-RUBY, __FILE__, __LINE__ + 1
            def initialize(*args, trim_mode: nil, eoutvar: '_erbout', &block)
              super(*args, trim_mode: trim_mode, eoutvar: eoutvar, &block)
              @_init = self.class.singleton_class
            end
          RUBY
        else
          def initialize(*args, &block)
            super
            @_init = self.class.singleton_class
          end
          ruby2_keywords :initialize if respond_to?(:ruby2_keywords, true)
        end

        def result(*args, &block)
          # Never call a method on @_init: a Marshal payload could make it a proxy
          # that answers `equal?` with true.
          unless self.class.singleton_class.equal?(@_init)
            raise ArgumentError, "not initialized"
          end
          super
        end
        ruby2_keywords :result if respond_to?(:ruby2_keywords, true)

        def def_method(*args, &block)
          unless self.class.singleton_class.equal?(@_init)
            raise ArgumentError, "not initialized"
          end
          super
        end
        ruby2_keywords :def_method if respond_to?(:ruby2_keywords, true)
      end)
    else
      # Ruby < 2 does not support `prepend`.

      # Rails LTS: Ruby 1.8.7 has no Object#singleton_class. active_support.rb loads this
      # already, but erb_patch should not depend on that.
      require 'active_support/core_ext/object/singleton_class' unless Object.method_defined?(:singleton_class)

      # Keep the original methods as UnboundMethods instead of `alias_method`
      # copies: a Marshal payload can `__send__` any method name to an ERB, and
      # an alias would be an unguarded way to run @src.
      initialize_without_guard = instance_method(:initialize)
      define_method(:initialize) do |*args, &block|
        initialize_without_guard.bind(self).call(*args, &block)
        @_init = self.class.singleton_class
      end
      private :initialize

      result_without_guard = instance_method(:result)
      define_method(:result) do |*args, &block|
        unless self.class.singleton_class.equal?(@_init)
          raise ArgumentError, "not initialized"
        end
        result_without_guard.bind(self).call(*args, &block)
      end

      def_method_without_guard = instance_method(:def_method)
      define_method(:def_method) do |*args, &block|
        unless self.class.singleton_class.equal?(@_init)
          raise ArgumentError, "not initialized"
        end
        def_method_without_guard.bind(self).call(*args, &block)
      end
    end
  end

end
