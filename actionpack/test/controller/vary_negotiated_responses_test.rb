require 'abstract_unit'
require 'railslts'

class VaryNegotiatedResponsesController < ActionController::Base
  def index
    response.headers['Vary'] = params[:vary] if params[:vary]
    respond_to do |format|
      format.html { render :text => "OK" }
      format.js   { render :text => "JS OK" }
      format.json { render :json => "JSON OK" }
      format.xml  { render :xml => "<root></root>" }
    end
  end

  def to_string
    render_to_string :text => "OK"
    redirect_to "http://test.host/"
  end

  def rescue_action(e) raise end
end

# Rails LTS: the vary_negotiated_responses option of rails_lts_options
# (GHSA-r9jg-fmfx-2gv6). The cases follow the Vary tests of Rails 6.1's
# integration_test.rb, adapted to how Rails 2.3 negotiates formats: without an
# Accept header, Request#accepts falls back to the Content-Type for every
# request, and ActionController::Base.use_accept_header = false takes the place
# of ignore_accept_header.
class VaryNegotiatedResponsesTest < ActionController::TestCase
  tests VaryNegotiatedResponsesController

  def setup
    super
    @original_configuration = RailsLts.configuration
    @original_use_accept_header = ActionController::Base.use_accept_header
    RailsLts.configuration = RailsLts::Configuration.new(:default => :hardened)
    ActionController::Base.use_accept_header = true
  end

  def teardown
    RailsLts.configuration = @original_configuration
    ActionController::Base.use_accept_header = @original_use_accept_header
    super
  end

  def test_setting_vary_header_when_format_is_negotiated_from_accept_header
    get_with_headers 'HTTP_ACCEPT' => 'application/json'
    assert_equal 'application/json', @response.content_type
    assert_equal 'Accept, X-Requested-With', @response.headers['Vary']
  end

  def test_setting_vary_header_when_request_is_xhr_with_accept_header
    get_with_headers 'HTTP_ACCEPT' => 'application/json', 'HTTP_X_REQUESTED_WITH' => 'XMLHttpRequest'
    assert_equal 'application/json', @response.content_type
    assert_equal 'Accept, X-Requested-With', @response.headers['Vary']
  end

  def test_setting_vary_header_when_request_has_no_accept_header
    get_with_headers({})
    assert_equal 'text/html', @response.content_type
    assert_equal 'Accept, Content-Type, X-Requested-With', @response.headers['Vary']
  end

  def test_setting_vary_header_when_format_depends_on_content_type
    get_with_headers 'CONTENT_TYPE' => 'application/xml'
    assert_equal 'application/xml', @response.content_type
    assert_equal 'Accept, Content-Type, X-Requested-With', @response.headers['Vary']
  end

  def test_setting_vary_header_when_request_has_a_browser_like_accept_header
    get_with_headers 'HTTP_ACCEPT' => 'text/html, */*'
    assert_equal 'text/html', @response.content_type
    assert_equal 'Accept, X-Requested-With', @response.headers['Vary']
  end

  def test_not_setting_vary_header_when_format_is_provided
    get_with_headers({ 'HTTP_ACCEPT' => 'text/html' }, { :format => 'json' })
    assert_equal 'application/json', @response.content_type
    assert_nil @response.headers['Vary']
  end

  def test_setting_vary_header_when_format_parameter_is_blank
    get_with_headers({ 'HTTP_ACCEPT' => 'application/json' }, { :format => '' })
    assert_equal 'application/json', @response.content_type
    assert_equal 'Accept, X-Requested-With', @response.headers['Vary']
  end

  def test_appending_to_vary_header_when_it_has_already_been_set
    get_with_headers({ 'HTTP_ACCEPT' => 'application/json' }, { :vary => 'Accept-Language' })
    assert_equal 'Accept-Language, Accept, X-Requested-With', @response.headers['Vary']
  end

  def test_not_appending_fields_already_in_vary_header_case_insensitively
    existing = 'accept, CONTENT-type, x-requested-with'
    get_with_headers({ 'CONTENT_TYPE' => 'application/xml' }, { :vary => existing })
    assert_equal 'application/xml', @response.content_type
    assert_equal existing, @response.headers['Vary']
  end

  def test_not_appending_to_wildcard_vary_header
    get_with_headers({ 'CONTENT_TYPE' => 'application/xml' }, { :vary => '*' })
    assert_equal 'application/xml', @response.content_type
    assert_equal '*', @response.headers['Vary']
  end

  def test_only_setting_x_requested_with_when_accept_header_is_not_used
    ActionController::Base.use_accept_header = false

    get_with_headers 'HTTP_ACCEPT' => 'application/json'
    assert_equal 'text/html', @response.content_type
    assert_equal 'X-Requested-With', @response.headers['Vary']
  end

  def test_only_setting_x_requested_with_for_xhr_when_accept_header_is_not_used
    ActionController::Base.use_accept_header = false

    get_with_headers 'HTTP_ACCEPT' => 'application/json', 'HTTP_X_REQUESTED_WITH' => 'XMLHttpRequest'
    assert_equal 'text/javascript', @response.content_type
    assert_equal 'X-Requested-With', @response.headers['Vary']
  end

  def test_render_to_string_does_not_set_vary_header
    get :to_string
    assert_response :redirect
    assert_nil @response.headers['Vary']
  end

  def test_not_setting_vary_header_when_disabled
    RailsLts.configuration = RailsLts::Configuration.new(:default => :compatible)

    assert_no_vary_header_set
  end

  def test_not_setting_vary_header_when_disabled_explicitly
    RailsLts.configuration = RailsLts::Configuration.new(:default => :hardened, :vary_negotiated_responses => false)

    assert_no_vary_header_set
  end

  def test_not_setting_vary_header_without_configuration
    RailsLts.configuration = nil

    assert_no_vary_header_set
  end

  private

    def get_with_headers(headers, params = {})
      @request.env.delete('HTTP_ACCEPT')
      @request.env.delete('CONTENT_TYPE')
      @request.env.delete('HTTP_X_REQUESTED_WITH')
      @request.env.update(headers)
      get :index, params
    end

    def assert_no_vary_header_set
      get_with_headers 'HTTP_ACCEPT' => 'application/json'
      assert_equal 'application/json', @response.content_type
      assert_nil @response.headers['Vary']

      get_with_headers 'CONTENT_TYPE' => 'application/xml'
      assert_equal 'application/xml', @response.content_type
      assert_nil @response.headers['Vary']

      get_with_headers({ 'HTTP_ACCEPT' => 'application/json' }, { :vary => 'Accept-Language' })
      assert_equal 'Accept-Language', @response.headers['Vary']
    end
end
