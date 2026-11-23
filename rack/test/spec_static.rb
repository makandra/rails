require 'rack/static'
require 'rack/lint'
require 'rack/mock'
require 'tmpdir'
require 'fileutils'

class DummyApp
  def call(env)
    [200, {"Content-Type" => "text/plain"}, ["Hello World"]]
  end
end

describe Rack::Static do
  def static(app, *args)
    Rack::Lint.new Rack::Static.new(app, *args)
  end

  root = File.expand_path(File.dirname(__FILE__))

  OPTIONS = {:urls => ["/cgi"], :root => root}
  STATIC_OPTIONS = {:urls => [""], :root => "#{root}/static", :index => 'index.html'}
  HASH_OPTIONS = {:urls => {"/cgi/sekret" => 'cgi/test'}, :root => root}

  @request = Rack::MockRequest.new(static(DummyApp.new, OPTIONS))
  @static_request = Rack::MockRequest.new(static(DummyApp.new, STATIC_OPTIONS))
  @hash_request = Rack::MockRequest.new(static(DummyApp.new, HASH_OPTIONS))

  it "serves files" do
    res = @request.get("/cgi/test")
    res.should.be.ok
    res.body.should =~ /ruby/
  end

  it "does not serve files outside :urls" do
     res = @request.get("/cgi/../#{File.basename(__FILE__)}")
     res.should.be.ok
     res.body.should == "Hello World"
  end

  it "not allow directory traversal via root prefix bypass" do
    Dir.mktmpdir do |dir|
      # Naming this variable `root` would overshadow an existing variable from our enclosing scope.
      allowed_root = File.join(dir, "root")
      outside = "#{allowed_root}_test"
      FileUtils.mkdir_p(allowed_root)
      FileUtils.mkdir_p(outside)
      FileUtils.touch(File.join(outside, "test.txt"))

      app = Rack::Static.new(proc { |env| [403, {}, ""] }, :root => dir, :urls => ["/root"])
      res = Rack::MockRequest.new(app).get("/root_test/test.txt")

      res.should.be.forbidden
    end
  end

  it "404s if url root is known but it can't find the file" do
    res = @request.get("/cgi/foo")
    res.should.be.not_found
  end

  it "calls down the chain if url root is not known" do
    res = @request.get("/something/else")
    res.should.be.ok
    res.body.should == "Hello World"
  end

  it "calls down the chain if the decoded path is not valid UTF-8" do
    paths = ["/%ff"]
    # Ruby 1.8 has no encodings, so there Rack::File serves (404s) these
    paths += ["/cgi/%ff", "/cgi/%c0%ae%c0%ae/test"] if "".respond_to?(:valid_encoding?)
    paths.each do |path|
      res = @request.get(path)
      res.should.be.ok
      res.body.should == "Hello World"
    end
  end

  it "calls down the chain if the path has an invalid %-encoding" do
    app = static(DummyApp.new, OPTIONS)
    ["/%zz", "/cgi/%zz", "/cgi/%"].each do |path|
      # MockRequest refuses to build such a URI, but servers pass it through
      env = Rack::MockRequest.env_for("/")
      env["PATH_INFO"] = path
      res = Rack::MockResponse.new(*app.call(env))
      res.should.be.ok
      res.body.should == "Hello World"
    end
  end

  it "calls index file when requesting root in the given folder" do
    res = @static_request.get("/")
    res.should.be.ok
    res.body.should =~ /index!/

    res = @static_request.get("/other/")
    res.should.be.not_found

    res = @static_request.get("/another/")
    res.should.be.ok
    res.body.should =~ /another index!/
  end

  it "doesn't call index file if :index option was omitted" do
    res = @request.get("/")
    res.body.should == "Hello World"
  end

  it "serves hidden files" do
    res = @hash_request.get("/cgi/sekret")
    res.should.be.ok
    res.body.should =~ /ruby/
  end

  it "calls down the chain if the URI is not specified" do
    res = @hash_request.get("/something/else")
    res.should.be.ok
    res.body.should == "Hello World"
  end

  it "supports serving fixed cache-control (legacy option)" do
    opts = OPTIONS.merge(:cache_control => 'public')
    request = Rack::MockRequest.new(static(DummyApp.new, opts))
    res = request.get("/cgi/test")
    res.should.be.ok
    res.headers['Cache-Control'].should == 'public'
  end

  HEADER_OPTIONS = {:urls => ["/cgi"], :root => root, :header_rules => [
    [:all, {'Cache-Control' => 'public, max-age=100'}],
    [:fonts, {'Cache-Control' => 'public, max-age=200'}],
    [%w(png jpg), {'Cache-Control' => 'public, max-age=300'}],
    ['/cgi/assets/folder/', {'Cache-Control' => 'public, max-age=400'}],
    ['cgi/assets/javascripts', {'Cache-Control' => 'public, max-age=500'}],
    [/\.(css|erb)\z/, {'Cache-Control' => 'public, max-age=600'}]
  ]}
  @header_request = Rack::MockRequest.new(static(DummyApp.new, HEADER_OPTIONS))

  it "supports header rule :all" do
    # Headers for all files via :all shortcut
    res = @header_request.get('/cgi/assets/index.html')
    res.should.be.ok
    res.headers['Cache-Control'].should == 'public, max-age=100'
  end

  it "supports header rule :fonts" do
    # Headers for web fonts via :fonts shortcut
    res = @header_request.get('/cgi/assets/fonts/font.eot')
    res.should.be.ok
    res.headers['Cache-Control'].should == 'public, max-age=200'
  end

  it "supports file extension header rules provided as an Array" do
    # Headers for file extensions via array
    res = @header_request.get('/cgi/assets/images/image.png')
    res.should.be.ok
    res.headers['Cache-Control'].should == 'public, max-age=300'
  end

  it "supports folder rules provided as a String" do
    # Headers for files in folder via string
    res = @header_request.get('/cgi/assets/folder/test.js')
    res.should.be.ok
    res.headers['Cache-Control'].should == 'public, max-age=400'
  end

  it "supports folder header rules provided as a String not starting with a slash" do
    res = @header_request.get('/cgi/assets/javascripts/app.js')
    res.should.be.ok
    res.headers['Cache-Control'].should == 'public, max-age=500'
  end

  it "supports flexible header rules provided as Regexp" do
    # Flexible Headers via Regexp
    res = @header_request.get('/cgi/assets/stylesheets/app.css')
    res.should.be.ok
    res.headers['Cache-Control'].should == 'public, max-age=600'
  end

  it "prioritizes header rules over fixed cache-control setting (legacy option)" do
    opts = OPTIONS.merge(
      :cache_control => 'public, max-age=24',
      :header_rules => [
        [:all, {'Cache-Control' => 'public, max-age=42'}]
      ])

    request = Rack::MockRequest.new(static(DummyApp.new, opts))
    res = request.get("/cgi/test")
    res.should.be.ok
    res.headers['Cache-Control'].should == 'public, max-age=42'
  end

  it "applies :fonts header rules to URL-encoded paths" do
    res = @header_request.get('/cgi/assets/fonts/font%2Eeot')
    res.should.be.ok
    res.headers['Cache-Control'].should == 'public, max-age=200'
  end

  it "applies Array header rules to URL-encoded paths" do
    res = @header_request.get('/cgi/assets/images/image%2Epng')
    res.should.be.ok
    res.headers['Cache-Control'].should == 'public, max-age=300'
  end

  it "applies Regexp header rules to URL-encoded paths" do
    res = @header_request.get('/cgi/assets/stylesheets/app%2Ecss')
    res.should.be.ok
    res.headers['Cache-Control'].should == 'public, max-age=600'
  end

  it "escapes Array rule entries when building regexp" do
    opts = OPTIONS.merge(:header_rules => [
      [['p.g'], { 'cache-control' => 'public, max-age=999' }]
    ])
    request = Rack::MockRequest.new(static(DummyApp.new, opts))
    # "p.g" should not match "png" since the dot must be literal
    res = request.get('/cgi/assets/images/image.png')
    res.should.be.ok
    res.headers['Cache-Control'].should.be.nil
  end

  # GHSA-wvg4-6p58-3gh3
  SECRET_BODY = "<protected>top secret</protected>".freeze

  def with_normalized_app
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, "css"))
      FileUtils.mkdir_p(File.join(dir, "admin"))
      File.open(File.join(dir, "admin", "secret.html"), "w") { |f| f.write(SECRET_BODY) }

      opts = {
        :urls => ["/css", "/admin"],
        :root => dir,
        :header_rules => [
          [:all, { 'Cache-Control' => 'public, max-age=100' }],
          ['/admin/', {
            'Cache-Control' => 'private, no-store',
            'X-Frame-Options' => 'DENY'
          }]
        ]
      }

      yield Rack::MockRequest.new(static(DummyApp.new, opts))
    end
  end

  def assert_admin_headers_applied(res)
    res.should.be.ok
    res.body.should == SECRET_BODY
    res.headers['Cache-Control'].should == 'private, no-store'
    res.headers['X-Frame-Options'].should == 'DENY'
  end

  it "applies admin header rules for a dot-segment path" do
    with_normalized_app do |request|
      assert_admin_headers_applied(request.get("/css/../admin/secret.html"))
    end
  end

  it "applies admin header rules for a fully encoded dot-segment path" do
    with_normalized_app do |request|
      assert_admin_headers_applied(request.get("/css%2F..%2Fadmin%2Fsecret.html"))
    end
  end

  it "applies admin header rules for a mixed encoded dot-segment path" do
    with_normalized_app do |request|
      assert_admin_headers_applied(request.get("/foo/..%2Fadmin/secret.html"))
    end
  end

  it "applies admin header rules when dot segments are percent-encoded" do
    with_normalized_app do |request|
      assert_admin_headers_applied(request.get("/css/%2E%2E/admin/secret.html"))
    end
  end

end
