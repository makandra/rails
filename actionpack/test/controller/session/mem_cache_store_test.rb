require 'abstract_unit'

# You need to start a memcached server inorder to run these tests
class MemCacheStoreTest < ActionController::IntegrationTest
  class << self
    attr_accessor :app_under_test
  end

  # Rack::Lock in the dispatcher is not reentrant, so another request cannot run inside this one
  def self.log_out(request)
    app_under_test.send(:destroy, request.env)
  end

  class TestController < ActionController::Base
    def no_session_access
      head :ok
    end

    def set_session_value
      session[:foo] = "bar"
      head :ok
    end

    def set_serialized_session_value
      session[:foo] = SessionAutoloadTest::Foo.new
      head :ok
    end

    def get_session_value
      render :text => "foo: #{session[:foo].inspect}"
    end

    def get_session_id
      render :text => "#{request.session_options[:id]}"
    end

    def read_session_while_another_request_logs_out
      session[:foo]
      MemCacheStoreTest.log_out(request)
      head :ok
    end

    def write_session_while_another_request_logs_out
      session[:foo]
      MemCacheStoreTest.log_out(request)
      session[:foo] = "baz"
      head :ok
    end

    def get_reset_session_value
      render :text => "bar: #{session[:bar].inspect}"
    end

    def call_reset_session
      session[:bar]
      reset_session
      session[:bar] = "baz"
      head :ok
    end

    def rescue_action(e) raise end
  end

  begin
    DispatcherApp = ActionController::Dispatcher.new

    def test_setting_and_getting_session_value
      with_test_route_set do
        get '/set_session_value'
        assert_response :success
        assert cookies['_session_id']

        get '/get_session_value'
        assert_response :success
        assert_equal 'foo: "bar"', response.body
      end
    end

    def test_getting_nil_session_value
      with_test_route_set do
        get '/get_session_value'
        assert_response :success
        assert_equal 'foo: nil', response.body
      end
    end

    def test_setting_session_value_after_session_reset
      with_test_route_set do
        get '/set_session_value'
        assert_response :success
        assert cookies['_session_id']
        session_id = cookies['_session_id']

        get '/call_reset_session'
        assert_response :success
        assert_not_equal [], headers['Set-Cookie']

        get '/get_session_value'
        assert_response :success
        assert_equal 'foo: nil', response.body

        get '/get_session_id'
        assert_response :success
        assert_not_equal session_id, response.body
      end
    end

    def test_getting_session_value_after_session_reset
      with_test_route_set do
        get '/set_session_value'
        assert_response :success
        assert cookies['_session_id']
        session_id = cookies["_session_id"]

        get '/call_reset_session'
        assert_response :success
        assert_not_equal [], headers['Set-Cookie']

        cookies["_session_id"] = session_id # replace our new session_id with our old, pre-reset session_id

        get '/get_session_value'
        assert_response :success
        assert_equal 'foo: nil', response.body, "data for this session should have been obliterated from memcached"
      end
    end

    def test_getting_from_nonexistent_session
      with_test_route_set do
        get '/get_session_value'
        assert_response :success
        assert_equal 'foo: nil', response.body
        assert_nil cookies['_session_id'], "should only create session on write, not read"
      end
    end

    def test_getting_session_id
      with_test_route_set do
        get '/set_session_value'
        assert_response :success
        assert cookies['_session_id']
        session_id = cookies['_session_id']

        get '/get_session_id'
        assert_response :success
        assert_equal session_id, response.body, "should be able to read session id without accessing the session hash"
      end
    end

    def test_doesnt_write_session_cookie_if_session_id_is_already_exists
      with_test_route_set do
        get '/set_session_value'
        assert_response :success
        assert cookies['_session_id']

        get '/get_session_value'
        assert_response :success
        assert_equal nil, headers['Set-Cookie'], "should not resend the cookie again if session_id cookie is already exists"
      end
    end
    
    def test_deserializes_unloaded_class
      with_test_route_set do
        with_autoload_path "session_autoload_test" do        
          get '/set_serialized_session_value'
          assert_response :success
          assert cookies['_session_id']
        end
        with_autoload_path "session_autoload_test" do                
          get '/get_session_id'
          assert_response :success
        end
        with_autoload_path "session_autoload_test" do                
          get '/get_session_value'
          assert_response :success
          assert_equal 'foo: #<SessionAutoloadTest::Foo bar:"baz">', response.body, "should auto-load unloaded class"
        end
      end
    end

    def test_prevents_session_fixation
      with_test_route_set do
        get '/get_session_value'
        assert_response :success
        assert_equal 'foo: nil', response.body
        session_id = cookies['_session_id']

        reset!

        get '/set_session_value', :_session_id => session_id
        assert_response :success
        assert_equal nil, cookies['_session_id']
      end
    end

    def test_session_logged_out_during_a_request_stays_logged_out
      with_test_route_set do
        get '/set_session_value'
        session_id = cookies['_session_id']

        get '/read_session_while_another_request_logs_out'
        assert_response :success

        cookies['_session_id'] = session_id

        get '/get_session_value'
        assert_equal 'foo: nil', response.body
      end
    end

    def test_session_logged_out_during_a_writing_request_stays_logged_out
      with_test_route_set do
        get '/set_session_value'
        session_id = cookies['_session_id']

        get '/write_session_while_another_request_logs_out'
        assert_response :success

        cookies['_session_id'] = session_id

        get '/get_session_value'
        assert_equal 'foo: nil', response.body
      end
    end

    def test_session_reset_by_the_request_is_saved_under_the_new_id
      with_test_route_set do
        get '/set_session_value'
        old_session_id = cookies['_session_id']

        get '/call_reset_session'
        assert_response :success
        assert_not_equal old_session_id, cookies['_session_id']

        get '/get_reset_session_value'
        assert_equal 'bar: "baz"', response.body
      end
    end

    def test_request_with_an_unknown_session_id_gets_a_new_one
      with_test_route_set do
        get '/set_session_value'
        old_session_id = cookies['_session_id']

        get '/call_reset_session'
        cookies['_session_id'] = old_session_id

        get '/set_session_value'
        assert_not_equal old_session_id, cookies['_session_id']

        cookies['_session_id'] = old_session_id
        get '/get_session_value'
        assert_equal 'foo: nil', response.body
      end
    end
  rescue LoadError, RuntimeError
    $stderr.puts "Skipping MemCacheStoreTest tests. Start memcached and try again."
  end

  private
    def with_test_route_set(options = {})
      with_routing do |set|
        set.draw do |map|
          map.with_options :controller => "mem_cache_store_test/test" do |c|
            c.connect "/:action"
          end
        end
        
        options = { :key => '_session_id', :memcache_server => ENV.fetch('MEMCACHE_HOST', 'localhost') }.merge!(options)
        MemCacheStoreTest.app_under_test = ActionController::Session::MemCacheStore.new(DispatcherApp, options)
        @integration_session = open_session(MemCacheStoreTest.app_under_test)
        
        yield
      end
    end
end
