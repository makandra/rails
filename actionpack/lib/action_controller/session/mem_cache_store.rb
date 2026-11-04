begin
  require_library_or_gem 'memcache'
  require 'thread'
  module ActionController
    module Session
      class MemCacheStore < AbstractStore
        LOADED_SESSION_ID = 'action_controller.session.mem_cache_store.loaded_session_id'.freeze

        def initialize(app, options = {})
          # Support old :expires option
          options[:expire_after] ||= options[:expires]

          super

          @default_options = {
            :namespace => 'rack:session',
            :memcache_server => 'localhost:11211'
          }.merge(@default_options)

          @pool = options[:cache] || MemCache.new(@default_options[:memcache_server], @default_options)
          unless @pool.servers.any? { |s| s.alive? }
            raise "#{self} unable to find server during initialization."
          end
          @mutex = Mutex.new

          super
        end

        private
          def get_session(env, sid)
            begin
              if sid and session = @pool.get(sid)
                env[LOADED_SESSION_ID] = sid
              else
                # Rails LTS: keeping an unknown ID would let a request recreate a session
                # that another request deleted, and a later write would then restore it
                sid, session = generate_sid, {}
              end
            rescue MemCache::MemCacheError, Errno::ECONNREFUSED
              sid ||= generate_sid
              session = {}
            end
            [sid, session]
          end

          def set_session(env, sid, session_data)
            options = env['rack.session.options']
            expiry  = options[:expire_after] || 0
            return false if destroyed_since_loaded?(env, sid)
            @pool.set(sid, session_data, expiry)
            return true
          rescue MemCache::MemCacheError, Errno::ECONNREFUSED
            return false
          end
          
          def destroy(env)
            if sid = current_session_id(env)
              @pool.delete(sid)
            end
          rescue MemCache::MemCacheError, Errno::ECONNREFUSED
            false
          end
          
          # Writing back a session that another request deleted, such as on logout,
          # would restore it.
          def destroyed_since_loaded?(env, sid)
            env[LOADED_SESSION_ID] == sid && !@pool.get(sid, true)
          end
      end
    end
  end
rescue LoadError
  # MemCache wasn't available so neither can the store be
end
