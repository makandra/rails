require 'rack/utils'
require 'rack/mock'

describe Rack::Multipart do
  def multipart_fixture(name, boundary = "AaB03x")
    file = multipart_file(name)
    data = File.open(file, 'rb') { |io| io.read }

    type = "multipart/form-data; boundary=#{boundary}"
    length = data.respond_to?(:bytesize) ? data.bytesize : data.size

    { "CONTENT_TYPE" => type,
      "CONTENT_LENGTH" => length.to_s,
      :input => StringIO.new(data) }
  end

  def multipart_file(name)
    File.join(File.dirname(__FILE__), "multipart", name.to_s)
  end

  def with_multipart_limit(limit)
    previous = Rack::Utils.multipart_parser_bytesize_limit
    Rack::Utils.multipart_parser_bytesize_limit = limit
    yield
  ensure
    Rack::Utils.multipart_parser_bytesize_limit = previous
  end

  should "use 0 as the default multipart parser bytesize limit (no limit)" do
    Rack::Utils.multipart_parser_bytesize_limit.should.equal 0
  end

  should "raise an exception if Content-Length exceeds total bytesize limit" do
    with_multipart_limit(1024) do
      env = Rack::MockRequest.env_for("/",
        "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
        "CONTENT_LENGTH" => "2048",
        :input => StringIO.new("--AaB03x--\r\n"))
      lambda {
        Rack::Multipart.parse_multipart(env)
      }.should.raise(EOFError)
    end
  end

  should "allow requests within the total bytesize limit" do
    with_multipart_limit(1024 * 1024) do
      env = Rack::MockRequest.env_for("/", multipart_fixture(:text))
      params = Rack::Multipart.parse_multipart(env)
      params["submit-name"].should.equal "Larry"
    end
  end

  should "skip total bytesize check when limit is 0" do
    with_multipart_limit(0) do
      env = Rack::MockRequest.env_for("/", multipart_fixture(:text))
      params = Rack::Multipart.parse_multipart(env)
      params["submit-name"].should.equal "Larry"
    end
  end

  should "enforce total bytesize limit during streaming when Content-Length is absent" do
    with_multipart_limit(1) do
      fixture = multipart_fixture(:text)
      fixture.delete("CONTENT_LENGTH")
      env = Rack::MockRequest.env_for("/", fixture)
      env.delete("CONTENT_LENGTH")
      lambda {
        Rack::Multipart.parse_multipart(env)
      }.should.raise(EOFError)
    end
  end

  should "return nil if content type is not multipart" do
    env = Rack::MockRequest.env_for("/",
            "CONTENT_TYPE" => 'application/x-www-form-urlencoded')
    Rack::Multipart.parse_multipart(env).should.equal nil
  end

  should "raise an exception if there are multiple boundaries" do
    env = multipart_fixture(:content_type_and_no_filename)
    env["CONTENT_TYPE"] += "; Boundary=FooBar42x"
    env = Rack::MockRequest.env_for("/", env)
    lambda {
      Rack::Multipart.parse_multipart(env)
    }.should.raise(EOFError)

    # Real boundary last: greedy regex picks up AaB03x, body parses successfully without raising
    env = multipart_fixture(:content_type_and_no_filename)
    env["CONTENT_TYPE"] = "multipart/form-data; boundary=FooBar42x; Boundary=AaB03x"
    env = Rack::MockRequest.env_for("/", env)
    lambda {
      Rack::Multipart.parse_multipart(env)
    }.should.raise(EOFError)

    env = multipart_fixture(:content_type_and_no_filename)
    env["CONTENT_TYPE"] = "#{env["CONTENT_TYPE"].sub("boundary=", "boundary =")}; Boundary=FooBar42x"
    env = Rack::MockRequest.env_for("/", env)
    lambda {
      Rack::Multipart.parse_multipart(env)
    }.should.raise(EOFError)

    # Real boundary last: regex skips "boundary =" (space before =), matches Boundary=AaB03x, body parses successfully without raising
    env = multipart_fixture(:content_type_and_no_filename)
    env["CONTENT_TYPE"] = "multipart/form-data; boundary =FooBar42x; Boundary=AaB03x"
    env = Rack::MockRequest.env_for("/", env)
    lambda {
      Rack::Multipart.parse_multipart(env)
    }.should.raise(EOFError)

    env = multipart_fixture(:content_type_and_no_filename)
    env["CONTENT_TYPE"] = "#{env["CONTENT_TYPE"].sub("boundary=", "boundary =")}; Boundary =FooBar42x"
    env = Rack::MockRequest.env_for("/", env)
    lambda {
      Rack::Multipart.parse_multipart(env)
    }.should.raise(EOFError)
  end

  # GHSA-p8x9-v4hv-2w4g
  should "raise an exception if a boundary parameter precedes the one that is parsed" do
    [
      'multipart/form-data; boundary=; boundary=AaB03x',
      'multipart/form-data; boundary=""; boundary=AaB03x',
      'multipart/form-data; boundary=;boundary=AaB03x',
      "multipart/form-data; boundary=AaB03x; boundary*=utf-8''Zzz",
      "multipart/form-data; boundary*=utf-8''Zzz; boundary=AaB03x",
      'multipart/form-data; boundary=AaB03x; boundary*0=Zz; boundary*1=z',
    ].each do |content_type|
      env = multipart_fixture(:content_type_and_no_filename)
      env["CONTENT_TYPE"] = content_type
      env = Rack::MockRequest.env_for("/", env)
      lambda {
        Rack::Multipart.parse_multipart(env)
      }.should.raise(EOFError)
    end
  end

  # GHSA-r243-pfwh-7rpx
  def parse_boundary_or_error(content_type)
    Rack::Multipart::Parser.parse_boundary(content_type)
  rescue EOFError
    :eof_error
  end

  should "parse multipart upload with parameters after the boundary" do
    env = multipart_fixture(:content_type_and_no_filename)
    env["CONTENT_TYPE"] += "; charset=utf-8"
    env = Rack::MockRequest.env_for("/", env)
    Rack::Multipart.parse_multipart(env)["text"].should.equal "contents"
  end

  should "parse a single boundary parameter" do
    {
      'multipart/form-data; boundary=AaB03x; charset=utf-8' => 'AaB03x',
      'multipart/form-data; boundary="AaB03x"; charset=utf-8' => 'AaB03x',
      'multipart/form-data; boundary="a\"b"' => 'a"b',
      'multipart/form-data; boundary="a\\\\"' => 'a\\',
      'multipart/form-data; boundary="a\;"' => 'a;',
      'multipart/form-data; boundary="AaB03x,1"' => 'AaB03x,1',
      'multipart/form-data; boundary="AaB03x;1"' => 'AaB03x;1',
      'multipart/form-data; boundary=AaB03x ; charset=utf-8' => 'AaB03x',
      'multipart/form-data; x-boundary=other; boundary=AaB03x' => 'AaB03x',
      'multipart/form-data; foo.boundary=other; boundary=AaB03x' => 'AaB03x',
      'multipart/form-data; name="x;boundary=other"; boundary=AaB03x' => 'AaB03x',
      'multipart/form-data; name="a\";boundary=other"; boundary=AaB03x' => 'AaB03x',
      'multipart/form-data; name=" boundary=other"; boundary=AaB03x' => 'AaB03x',
      'multipart/form-data;; boundary=AaB03x;' => 'AaB03x',
      "multipart/form-data;\tboundary=AaB03x" => 'AaB03x',
      'Multipart/Form-Data; Boundary=AaB03x' => 'AaB03x',
      %q{multipart/form-data; boundary=!#$%&'*+-.^_`|~09Az} => %q{!#$%&'*+-.^_`|~09Az},
    }.each do |content_type, boundary|
      [content_type, parse_boundary_or_error(content_type)].should.equal [content_type, boundary]
    end
  end

  should "not use a boundary from a parameter not named boundary" do
    [
      nil,
      'multipart/form-data; x-boundary=other',
      'multipart/form-data; foo.boundary=other',
      'multipart/form-data; name="x;boundary=other"',
      'multipart/form-data; name="a\";boundary=other"',
      'multipart/form-data; name=" boundary=other"',
      "multipart/form-data; boundary*=utf-8''Zzz",
      'multipart/form-data',
      'multipart/form-data; charset=utf-8',
      'multipart/',
      'multipart/ form-data; boundary=AaB03x',
      'application/x-www-form-urlencoded; boundary=AaB03x',
      'text/plain; x="multipart/form-data; boundary=AaB03x"',
    ].each do |content_type|
      [content_type, parse_boundary_or_error(content_type)].should.equal [content_type, nil]
    end
  end

  should "raise an exception for a boundary parameter combined with an RFC 2231 boundary parameter" do
    [
      "multipart/form-data; boundary=AaB03x; boundary*=utf-8''Zzz",
      "multipart/form-data; boundary*=utf-8''Zzz; boundary=AaB03x",
      'multipart/form-data; boundary=AaB03x; boundary*0=Zz; boundary*1=z',
      'multipart/form-data; boundary*0=Zz; boundary*1=z; boundary=AaB03x',
      "multipart/form-data; boundary=AaB03x; boundary*0*=utf-8''Zz; boundary*1=z",
      'multipart/form-data; BOUNDARY=AaB03x; Boundary*=Zzz',
      'multipart/form-data; boundary*0=Zz; boundary*1=z',
    ].each do |content_type|
      [content_type, parse_boundary_or_error(content_type)].should.equal [content_type, :eof_error]
    end
  end

  should "raise an exception for an invalid boundary parameter" do
    [
      'multipart/form-data; boundary=',
      'multipart/form-data; boundary=""',
      'multipart/form-data; boundary="AaB03x"junk',
      'multipart/form-data; boundary=a"b',
      'multipart/form-data; boundary=a,b',
      "multipart/form-data; boundary=a\0b",
      'multipart/form-data; boundary= AaB03x',
      'multipart/form-data; x=boundary=AaB03x',
      'multipart/form-data; charset=utf-8 boundary=AaB03x',
      'multipart/form-data, boundary=AaB03x',
      'multipart/form-data; boundary =AaB03x',
      'multipart/form-data; boundary',
      'multipart/form-data; foo; boundary=AaB03x',
      'multipart/form-data; boundary="AaB03x',
    ].each do |content_type|
      [content_type, parse_boundary_or_error(content_type)].should.equal [content_type, :eof_error]
    end
  end

  should "parse multipart upload with boundary= inside quoted boundary" do
    fixture = multipart_fixture(:text, %(",boundary=AaB03x"))
    body = fixture[:input].read.gsub("--AaB03x", "--,boundary=AaB03x")
    fixture[:input] = StringIO.new(body)
    fixture["CONTENT_LENGTH"] = body.size.to_s
    env = Rack::MockRequest.env_for("/", fixture)
    params = Rack::Multipart.parse_multipart(env)
    params["submit-name"].should.equal "Larry"
    params["submit-name-with-content"].should.equal "Berry"
    params["files"][:filename].should.equal "file1.txt"
    params["files"][:tempfile].read.should.equal "contents"
  end

  should "not parse parts delimited by a truncation of a quoted boundary" do
    body = "--safe,X\r\ncontent-disposition: form-data; name=\"comment\"\r\n\r\nhello\r\n--safe,X--\r\n" +
      "--safe\r\ncontent-disposition: form-data; name=\"upload\"; filename=\"shell.php\"\r\n\r\nsmuggled\r\n--safe--\r\n"
    env = Rack::MockRequest.env_for("/",
      "CONTENT_TYPE" => 'multipart/form-data; boundary="safe,X"',
      "CONTENT_LENGTH" => body.size.to_s,
      :input => StringIO.new(body))
    params = Rack::Multipart.parse_multipart(env)
    params.should.equal "comment" => "hello"
  end

  should "parse multipart content when content type present but filename is not" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:content_type_and_no_filename))
    params = Rack::Multipart.parse_multipart(env)
    params["text"].should.equal "contents"
  end

  should "raise RangeError if the key space is exhausted" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:content_type_and_no_filename))

    old, Rack::Utils.key_space_limit = Rack::Utils.key_space_limit, 1
    begin
      lambda { Rack::Multipart.parse_multipart(env) }.should.raise(RangeError)
    ensure
      Rack::Utils.key_space_limit = old
    end
  end

  should "parse multipart form webkit style" do
    env = Rack::MockRequest.env_for '/', multipart_fixture(:webkit)
    env['CONTENT_TYPE'] = "multipart/form-data; boundary=----WebKitFormBoundaryWLHCs9qmcJJoyjKR"
    params = Rack::Multipart.parse_multipart(env)
    params['profile']['bio'].should.include 'hello'
  end

  should "reject insanely long boundaries" do
    # using a pipe since a tempfile can use up too much space
    rd, wr = IO.pipe

    # we only call rewind once at start, so make sure it succeeds
    # and doesn't hit ESPIPE
    def rd.rewind; end
    wr.sync = true

    # mock out length to make this pipe look like a Tempfile
    def rd.length
      1024 * 1024 * 8
    end

    # write to a pipe in a background thread, this will write a lot
    # unless Rack (properly) shuts down the read end
    thr = Thread.new do
      begin
        wr.write("--AaB03x")

        # make the initial boundary a few gigs long
        longer = "0123456789" * 1024 * 1024
        (1024 * 1024).times { wr.write(longer) }

        wr.write("\r\n")
        wr.write('Content-Disposition: form-data; name="a"; filename="a.txt"')
        wr.write("\r\n")
        wr.write("Content-Type: text/plain\r\n")
        wr.write("\r\na")
        wr.write("--AaB03x--\r\n")
        wr.close
      rescue => err # this is EPIPE if Rack shuts us down
        err
      end
    end

    fixture = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => rd.length.to_s,
      :input => rd,
    }

    env = Rack::MockRequest.env_for '/', fixture
    lambda {
      Rack::Multipart.parse_multipart(env)
    }.should.raise(EOFError)
    rd.close

    err = thr.value
    err.should.be.instance_of Errno::EPIPE
    wr.close
  end

  should "reject excessive data before boundary" do
    rd, wr = IO.pipe
    def rd.rewind; end
    wr.sync = true

    thr = Thread.new do
      begin
        longer = "0123456789" * 1024 * 1024
        (1024 * 1024).times do
           wr.write(longer)
        end

        wr.write("\r\n\r\n--AaB03x")
        wr.write("\r\n")
        wr.write('content-disposition: form-data; name="a"; filename="a.txt"')
        wr.write("\r\n")
        wr.write("content-type: text/plain\r\n")
        wr.write("\r\na")
        wr.write("--AaB03x--\r\n")
        wr.close
      rescue => err # this is EPIPE if Rack shuts us down
        err
      end
    end

    fixture = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      :input => rd,
    }

    env = Rack::MockRequest.env_for '/', fixture
    lambda {
      Rack::Multipart.parse_multipart(env)
    }.should.raise(EOFError).message.should.equal "multipart boundary not found within limit"
    rd.close

    err = thr.value
    err.should.be.instance_of Errno::EPIPE
    wr.close
  end

  def multipart_with_preamble(preamble)
    data = preamble + "--AaB03x\r\n" +
      "Content-Disposition: form-data; name=\"a\"\r\n" +
      "\r\n" +
      "b\r\n" +
      "--AaB03x--\r\n"
    Rack::MockRequest.env_for("/",
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => Rack::Utils.bytesize(data).to_s,
      :input => StringIO.new(data))
  end

  should "reject a preamble of many short lines before the boundary" do
    env = multipart_with_preamble("\n" * (2 * 1024 * 1024))
    lambda {
      Rack::Multipart.parse_multipart(env)
    }.should.raise(EOFError).message.should.equal "multipart boundary not found within limit"
  end

  should "reject a preamble just above the limit" do
    env = multipart_with_preamble("\n" * (1024 * 1024 + 1))
    lambda {
      Rack::Multipart.parse_multipart(env)
    }.should.raise(EOFError).message.should.equal "multipart boundary not found within limit"
  end

  should "accept a preamble of exactly the limit" do
    params = Rack::Multipart.parse_multipart(multipart_with_preamble("\n" * (1024 * 1024)))
    params["a"].should.equal "b"
  end

  should "accept a short preamble" do
    preamble = "This is a preamble.\r\n\r\n\n\nIt is ignored.\r\n" +
      "x--AaB03x\r\nContent-Disposition: form-data; name=\"c\"\r\n\r\nd\r\n"
    params = Rack::Multipart.parse_multipart(multipart_with_preamble(preamble))
    params["a"].should.equal "b"
    params.should.not.include "c"
  end

  should "accept a preamble of 32 KB" do
    preamble = "This is a preamble.\r\n" + ("\n" * 32 * 1024)
    params = Rack::Multipart.parse_multipart(multipart_with_preamble(preamble))
    params["a"].should.equal "b"
  end

  should "accept a preamble of 512 KB" do
    preamble = ("x" * 99 + "\n") * (512 * 1024 / 100)
    params = Rack::Multipart.parse_multipart(multipart_with_preamble(preamble))
    params["a"].should.equal "b"
  end

  should "accept a preamble spanning several reads" do
    # The first boundary line straddles the end of the first read.
    preamble = ("preamble line\r\n\n" * 1000) + "--AaB03x-not-the-boundary\r\n"
    preamble << "x" * (Rack::Multipart::Parser::BUFSIZE - 5 - Rack::Utils.bytesize(preamble) % Rack::Multipart::Parser::BUFSIZE) + "\n"
    params = Rack::Multipart.parse_multipart(multipart_with_preamble(preamble))
    params["a"].should.equal "b"
  end

  should "reject excessive mime header size" do
    rd, wr = IO.pipe
    def rd.rewind; end
    wr.sync = true

    thr = Thread.new do
      begin
        wr.write("\r\n\r\n--AaB03x")
        wr.write("\r\n")
        wr.write('content-disposition: form-data; name="a"; filename="a.txt"')
        wr.write("\r\n")
        wr.write("content-type: text/plain\r\n")
        longer = "0123456789"
        (1024 * 1024).times do
          wr.write(longer)
        end
        wr.write("\r\n\r\na")
        wr.write("--AaB03x--\r\n")
        wr.close
      rescue => err # this is EPIPE if Rack shuts us down
        err
      end
    end

    fixture = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      :input => rd,
    }

    env = Rack::MockRequest.env_for '/', fixture
    lambda {
      Rack::Multipart.parse_multipart(env)
    }.should.raise(EOFError).message.should.equal "multipart mime part header too large"
    rd.close

    err = thr.value
    err.should.be.instance_of Errno::EPIPE
    wr.close
  end

  should "reject excessive buffered mime data size in a single parameter" do
     rd, wr = IO.pipe
     def rd.rewind; end
     wr.sync = true

     thr = Thread.new do
       begin
         wr.write("--AaB03x")
         wr.write("\r\n")
         wr.write('content-disposition:  form-data; name="a"')
         wr.write("\r\n")
         wr.write("content-type: text/plain\r\n")
         wr.write("\r\n")
         wr.write("0" * 17 * 1024 * 1024)
         wr.write("--AaB03x--\r\n")
         wr.close
       rescue Errno::EPIPE
         # broken pipe is fine in case the server stops reading
       end
       true
     end

     fixture = {
       "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
       :input => rd,
     }

     env = Rack::MockRequest.env_for '/', fixture
     lambda {
       Rack::Multipart.parse_multipart(env)
     }.should.raise(EOFError).message.should.equal "multipart data over retained size limit"
     rd.close

     thr.value.should.equal true
     wr.close
   end

   should "reject excessive buffered mime data size when split into multiple parameters" do
     rd, wr = IO.pipe
     def rd.rewind; end
     wr.sync = true

     thr = Thread.new do
       4.times do |i|
         wr.write("\r\n--AaB03x")
         wr.write("\r\n")
         wr.write("content-disposition: form-data; name=\"a#{i}\"")
         wr.write("\r\n")
         wr.write("content-type: text/plain\r\n")
         wr.write("\r\n")
         wr.write("0" * 4 * 1024 * 1024)
       end
       wr.write("\r\n--AaB03x--\r\n")
       wr.close
       true
     end

     fixture = {
       "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
       :input => rd,
     }

     env = Rack::MockRequest.env_for '/', fixture
     lambda {
        Rack::Multipart.parse_multipart(env).keys
     }.should.raise(EOFError).message.should.equal "multipart data over retained size limit"
     rd.close

     thr.value.should.equal true
     wr.close unless wr.closed?
   end

   should "allow large nonbuffered mime parameters" do
     rd, wr = IO.pipe
     def rd.rewind; end
     wr.sync = true

     thr = Thread.new do
       wr.write("\r\n\r\n--AaB03x")
       wr.write("\r\n")
       wr.write('content-disposition: form-data; name="a"; filename="a.txt"')
       wr.write("\r\n")
       wr.write("content-type: text/plain\r\n")
       wr.write("\r\n")
       wr.write("0" * 16 * 1024 * 1024)
       wr.write("\r\n--AaB03x--\r\n")
       wr.close
       true
     end

     fixture = {
       "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
       "CONTENT_LENGTH" => (17 * 1024 * 1024).to_s,
       :input => rd,
     }

     env = Rack::MockRequest.env_for '/', fixture
     Rack::Multipart.parse_multipart(env)['a'][:tempfile].read.bytesize.should.equal(16 * 1024 * 1024)
     rd.close

     thr.value.should.equal true
     wr.close unless wr.closed?
   end

  should "parse multipart upload with text file" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:text))
    params = Rack::Multipart.parse_multipart(env)
    params["submit-name"].should.equal "Larry"
    params["submit-name-with-content"].should.equal "Berry"
    params["files"][:type].should.equal "text/plain"
    params["files"][:filename].should.equal "file1.txt"
    params["files"][:head].should.equal "Content-Disposition: form-data; " +
      "name=\"files\"; filename=\"file1.txt\"\r\n" +
      "Content-Type: text/plain\r\n"
    params["files"][:name].should.equal "files"
    params["files"][:tempfile].read.should.equal "contents"
  end

  should "parse multipart upload with nested parameters" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:nested))
    params = Rack::Multipart.parse_multipart(env)
    params["foo"]["submit-name"].should.equal "Larry"
    params["foo"]["files"][:type].should.equal "text/plain"
    params["foo"]["files"][:filename].should.equal "file1.txt"
    params["foo"]["files"][:head].should.equal "Content-Disposition: form-data; " +
      "name=\"foo[files]\"; filename=\"file1.txt\"\r\n" +
      "Content-Type: text/plain\r\n"
    params["foo"]["files"][:name].should.equal "foo[files]"
    params["foo"]["files"][:tempfile].read.should.equal "contents"
  end

  should "parse multipart upload with binary file" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:binary))
    params = Rack::Multipart.parse_multipart(env)
    params["submit-name"].should.equal "Larry"
    params["files"][:type].should.equal "image/png"
    params["files"][:filename].should.equal "rack-logo.png"
    params["files"][:head].should.equal "Content-Disposition: form-data; " +
      "name=\"files\"; filename=\"rack-logo.png\"\r\n" +
      "Content-Type: image/png\r\n"
    params["files"][:name].should.equal "files"
    params["files"][:tempfile].read.length.should.equal 26473
  end

  should "parse multipart upload with empty file" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:empty))
    params = Rack::Multipart.parse_multipart(env)
    params["submit-name"].should.equal "Larry"
    params["files"][:type].should.equal "text/plain"
    params["files"][:filename].should.equal "file1.txt"
    params["files"][:head].should.equal "Content-Disposition: form-data; " +
      "name=\"files\"; filename=\"file1.txt\"\r\n" +
      "Content-Type: text/plain\r\n"
    params["files"][:name].should.equal "files"
    params["files"][:tempfile].read.should.equal ""
  end

  should "parse multipart upload with filename with semicolons" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:semicolon))
    params = Rack::Multipart.parse_multipart(env)
    params["files"][:type].should.equal "text/plain"
    params["files"][:filename].should.equal "fi;le1.txt"
    params["files"][:head].should.equal "Content-Disposition: form-data; " +
      "name=\"files\"; filename=\"fi;le1.txt\"\r\n" +
      "Content-Type: text/plain\r\n"
    params["files"][:name].should.equal "files"
    params["files"][:tempfile].read.should.equal "contents"
  end

  should "parse multipart upload with filename containing ;filename=" do
    data = <<-EOF
--AaB03x\r
Content-Disposition: form-data; name="files"; filename="invoice.pdf; filename=run.exe;.pdf"\r
Content-Type: text/plain\r
\r
contents\r
--AaB03x--\r
    EOF

    options = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data)
    }
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Multipart.parse_multipart(env)
    params["files"][:filename].should.equal "invoice.pdf; filename=run.exe;.pdf"
  end

  should "only read the filename from the Content-Disposition header" do
    data = <<-EOF
--AaB03x\r
Content-Disposition: form-data; name="files"; filename="file1.txt"\r
; filename="other.exe"\r
X-Other: x; filename="other.exe"\r
Content-Type: text/plain\r
\r
contents\r
--AaB03x--\r
    EOF

    options = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data)
    }
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Multipart.parse_multipart(env)
    params["files"][:filename].should.equal "file1.txt"
  end

  should "parse the filename parameter case-insensitively" do
    data = <<-EOF
--AaB03x\r
Content-Disposition: form-data; name="files"; FileName="file1.txt"\r
Content-Type: text/plain\r
\r
contents\r
--AaB03x--\r
    EOF

    options = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data)
    }
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Multipart.parse_multipart(env)
    params["files"][:filename].should.equal "file1.txt"
  end

  should "not include file params if no file was selected" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:none))
    params = Rack::Multipart.parse_multipart(env)
    params["submit-name"].should.equal "Larry"
    params["files"].should.equal nil
    params.keys.should.not.include "files"
  end

  should "use Content-ID header for the name, if no name is given" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:content_id))
    params = Rack::Multipart.parse_multipart(env)
    params["name-via-content-id"].should.equal "Larry"
    params["name-via-disposition"].should.equal "Berry"
  end

  should "parse multipart/mixed" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:mixed_files))
    params = Rack::Utils::Multipart.parse_multipart(env)
    params["foo"].should.equal "bar"
    params["files"].should.be.instance_of String
    params["files"].size.should.equal 252
  end

  should "parse IE multipart upload and clean up filename" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:ie))
    params = Rack::Multipart.parse_multipart(env)
    params["files"][:type].should.equal "text/plain"
    params["files"][:filename].should.equal "file1.txt"
    params["files"][:head].should.equal "Content-Disposition: form-data; " +
      "name=\"files\"; " +
      'filename="C:\Documents and Settings\Administrator\Desktop\file1.txt"' +
      "\r\nContent-Type: text/plain\r\n"
    params["files"][:name].should.equal "files"
    params["files"][:tempfile].read.should.equal "contents"
  end

  should "parse filename and modification param" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:filename_and_modification_param))
    params = Rack::Multipart.parse_multipart(env)
    params["files"][:type].should.equal "image/jpeg"
    params["files"][:filename].should.equal "genome.jpeg"
    params["files"][:head].should.equal "Content-Type: image/jpeg\r\n" +
      "Content-Disposition: attachment; " +
      "name=\"files\"; " +
      "filename=genome.jpeg; " +
      "modification-date=\"Wed, 12 Feb 1997 16:29:51 -0500\";\r\n" +
      "Content-Description: a complete map of the human genome\r\n"
    params["files"][:name].should.equal "files"
    params["files"][:tempfile].read.should.equal "contents"
  end

  should "parse filename with escaped quotes" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:filename_with_escaped_quotes))
    params = Rack::Multipart.parse_multipart(env)
    params["files"][:type].should.equal "application/octet-stream"
    params["files"][:filename].should.equal "escape \"quotes"
    params["files"][:head].should.equal "Content-Disposition: form-data; " +
      "name=\"files\"; " +
      "filename=\"escape \\\"quotes\"\r\n" +
      "Content-Type: application/octet-stream\r\n"
    params["files"][:name].should.equal "files"
    params["files"][:tempfile].read.should.equal "contents"
  end

  should "parse filename with percent escaped quotes" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:filename_with_percent_escaped_quotes))
    params = Rack::Multipart.parse_multipart(env)
    params["files"][:type].should.equal "application/octet-stream"
    params["files"][:filename].should.equal "escape \"quotes"
    params["files"][:head].should.equal "Content-Disposition: form-data; " +
      "name=\"files\"; " +
      "filename=\"escape %22quotes\"\r\n" +
      "Content-Type: application/octet-stream\r\n"
    params["files"][:name].should.equal "files"
    params["files"][:tempfile].read.should.equal "contents"
  end

  should "parse filename with escaped quotes and modification param" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:filename_with_escaped_quotes_and_modification_param))
    params = Rack::Multipart.parse_multipart(env)
    params["files"][:type].should.equal "image/jpeg"
    params["files"][:filename].should.equal "\"human\" genome.jpeg"
    params["files"][:head].should.equal "Content-Type: image/jpeg\r\n" +
      "Content-Disposition: attachment; " +
      "name=\"files\"; " +
      "filename=\"\\\"human\\\" genome.jpeg\"; " +
      "modification-date=\"Wed, 12 Feb 1997 16:29:51 -0500\";\r\n" +
      "Content-Description: a complete map of the human genome\r\n"
    params["files"][:name].should.equal "files"
    params["files"][:tempfile].read.should.equal "contents"
  end

  should "parse filename with unescaped percentage characters" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:filename_with_unescaped_percentages, "----WebKitFormBoundary2NHc7OhsgU68l3Al"))
    params = Rack::Multipart.parse_multipart(env)
    files = params["document"]["attachment"]
    files[:type].should.equal "image/jpeg"
    files[:filename].should.equal "100% of a photo.jpeg"
    files[:head].should.equal <<-MULTIPART
Content-Disposition: form-data; name="document[attachment]"; filename="100% of a photo.jpeg"\r
Content-Type: image/jpeg\r
    MULTIPART

    files[:name].should.equal "document[attachment]"
    files[:tempfile].read.should.equal "contents"
  end

  should "parse filename with unescaped percentage characters that look like partial hex escapes" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:filename_with_unescaped_percentages2, "----WebKitFormBoundary2NHc7OhsgU68l3Al"))
    params = Rack::Multipart.parse_multipart(env)
    files = params["document"]["attachment"]
    files[:type].should.equal "image/jpeg"
    files[:filename].should.equal "100%a"
    files[:head].should.equal <<-MULTIPART
Content-Disposition: form-data; name="document[attachment]"; filename="100%a"\r
Content-Type: image/jpeg\r
    MULTIPART

    files[:name].should.equal "document[attachment]"
    files[:tempfile].read.should.equal "contents"
  end

  should "parse filename with unescaped percentage characters that look like partial hex escapes" do
    env = Rack::MockRequest.env_for("/", multipart_fixture(:filename_with_unescaped_percentages3, "----WebKitFormBoundary2NHc7OhsgU68l3Al"))
    params = Rack::Multipart.parse_multipart(env)
    files = params["document"]["attachment"]
    files[:type].should.equal "image/jpeg"
    files[:filename].should.equal "100%"
    files[:head].should.equal <<-MULTIPART
Content-Disposition: form-data; name="document[attachment]"; filename="100%"\r
Content-Type: image/jpeg\r
    MULTIPART

    files[:name].should.equal "document[attachment]"
    files[:tempfile].read.should.equal "contents"
  end

  it "rewinds input after parsing upload" do
    options = multipart_fixture(:text)
    input = options[:input]
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Multipart.parse_multipart(env)
    params["submit-name"].should.equal "Larry"
    params["files"][:filename].should.equal "file1.txt"
    input.read.length.should.equal 307
  end

  it "builds multipart body" do
    files = Rack::Multipart::UploadedFile.new(multipart_file("file1.txt"))
    data  = Rack::Multipart.build_multipart("submit-name" => "Larry", "files" => files)

    options = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data)
    }
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Multipart.parse_multipart(env)
    params["submit-name"].should.equal "Larry"
    params["files"][:filename].should.equal "file1.txt"
    params["files"][:tempfile].read.should.equal "contents"
  end

  it "builds nested multipart body" do
    files = Rack::Multipart::UploadedFile.new(multipart_file("file1.txt"))
    data  = Rack::Multipart.build_multipart("people" => [{"submit-name" => "Larry", "files" => files}])

    options = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data)
    }
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Multipart.parse_multipart(env)
    params["people"][0]["submit-name"].should.equal "Larry"
    params["people"][0]["files"][:filename].should.equal "file1.txt"
    params["people"][0]["files"][:tempfile].read.should.equal "contents"
  end

  it "can parse fields that end at the end of the buffer" do
    input = File.read(multipart_file("bad_robots"))

    req = Rack::Request.new Rack::MockRequest.env_for("/",
                      "CONTENT_TYPE" => "multipart/form-data; boundary=1yy3laWhgX31qpiHinh67wJXqKalukEUTvqTzmon",
                      "CONTENT_LENGTH" => input.size,
                      :input => input)

    req.POST['file.path'].should.equal "/var/tmp/uploads/4/0001728414"
    req.POST['addresses'].should.not.equal nil
  end

  it "builds complete params with the chunk size of 16384 slicing exactly on boundary" do
    begin
      previous_limit = Rack::Utils.multipart_part_limit
      Rack::Utils.multipart_part_limit = 256

      data = File.open(multipart_file("fail_16384_nofile"), 'rb') { |f| f.read }.gsub(/\n/, "\r\n")
      options = {
        "CONTENT_TYPE" => "multipart/form-data; boundary=----WebKitFormBoundaryWsY0GnpbI5U7ztzo",
        "CONTENT_LENGTH" => data.length.to_s,
        :input => StringIO.new(data)
      }
      env = Rack::MockRequest.env_for("/", options)
      params = Rack::Multipart.parse_multipart(env)

      params.should.not.equal nil
      params.keys.should.include "AAAAAAAAAAAAAAAAAAA"
      params["AAAAAAAAAAAAAAAAAAA"].keys.should.include "PLAPLAPLA_MEMMEMMEMM_ATTRATTRER"
      params["AAAAAAAAAAAAAAAAAAA"]["PLAPLAPLA_MEMMEMMEMM_ATTRATTRER"].keys.should.include "new"
      params["AAAAAAAAAAAAAAAAAAA"]["PLAPLAPLA_MEMMEMMEMM_ATTRATTRER"]["new"].keys.should.include "-2"
      params["AAAAAAAAAAAAAAAAAAA"]["PLAPLAPLA_MEMMEMMEMM_ATTRATTRER"]["new"]["-2"].keys.should.include "ba_unit_id"
      params["AAAAAAAAAAAAAAAAAAA"]["PLAPLAPLA_MEMMEMMEMM_ATTRATTRER"]["new"]["-2"]["ba_unit_id"].should.equal "1017"
    ensure
      Rack::Utils.multipart_part_limit = previous_limit
    end
  end

 should "not reach a multi-part limit" do
    begin
      previous_limit = Rack::Utils.multipart_part_limit
      Rack::Utils.multipart_part_limit = 4

      env = Rack::MockRequest.env_for '/', multipart_fixture(:three_files_three_fields)
      params = Rack::Multipart.parse_multipart(env)
      params['reply'].should.equal 'yes'
      params['to'].should.equal 'people'
      params['from'].should.equal 'others'
    ensure
      Rack::Utils.multipart_part_limit = previous_limit
    end
  end

  should "reach a multipart limit" do
    begin
      previous_limit = Rack::Utils.multipart_part_limit
      Rack::Utils.multipart_part_limit = 3

      env = Rack::MockRequest.env_for '/', multipart_fixture(:three_files_three_fields)
      lambda { Rack::Multipart.parse_multipart(env) }.should.raise(Rack::Multipart::MultipartLimitError)
    ensure
      Rack::Utils.multipart_part_limit = previous_limit
    end
  end

  should "reach a multipart total limit" do
    begin
      previous_limit = Rack::Utils.multipart_total_part_limit
      Rack::Utils.multipart_total_part_limit = 5

      env = Rack::MockRequest.env_for '/', multipart_fixture(:three_files_three_fields)
      lambda { Rack::Multipart.parse_multipart(env) }.should.raise(Rack::Multipart::MultipartTotalPartLimitError)
    ensure
      Rack::Utils.multipart_total_part_limit = previous_limit
    end
  end

  should "close tempfiles when reaching a limit" do
    begin
      previous_limit = Rack::Utils.multipart_total_part_limit
      Rack::Utils.multipart_total_part_limit = 5

      env = Rack::MockRequest.env_for '/', multipart_fixture(:three_files_three_fields)
      Rack::Multipart.parse_multipart(env)
    rescue Rack::Multipart::MultipartTotalPartLimitError
      # ignore
    ensure
      Rack::Utils.multipart_total_part_limit = previous_limit
      tempfiles = env['rack.tempfiles']
      tempfiles.size.should > 0
      tempfiles.each do |tempfile|
        tempfile.closed?.should.equal true
      end
    end
  end

  should "return nil if no UploadedFiles were used" do
    data = Rack::Multipart.build_multipart("people" => [{"submit-name" => "Larry", "files" => "contents"}])
    data.should.equal nil
  end

  should "raise ArgumentError if params is not a Hash" do
    lambda { Rack::Multipart.build_multipart("foo=bar") }.
      should.raise(ArgumentError).
      message.should.equal "value must be a Hash"
  end

  it "can parse fields with a content type" do
    data = <<-EOF
--1yy3laWhgX31qpiHinh67wJXqKalukEUTvqTzmon\r
Content-Disposition: form-data; name="description"\r
Content-Type: text/plain"\r
\r
Very very blue\r
--1yy3laWhgX31qpiHinh67wJXqKalukEUTvqTzmon--\r
EOF
    options = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=1yy3laWhgX31qpiHinh67wJXqKalukEUTvqTzmon",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data)
    }
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Utils::Multipart.parse_multipart(env)

    params.should.equal({"description"=>"Very very blue"})
  end

  should "parse multipart upload with no content-length header" do
    env = Rack::MockRequest.env_for '/', multipart_fixture(:webkit)
    env['CONTENT_TYPE'] = "multipart/form-data; boundary=----WebKitFormBoundaryWLHCs9qmcJJoyjKR"
    env.delete 'CONTENT_LENGTH'
    params = Rack::Multipart.parse_multipart(env)
    params['profile']['bio'].should.include 'hello'
  end

  should "parse very long unquoted multipart file names" do
    data = <<-EOF
--AaB03x\r
Content-Type: text/plain\r
Content-Disposition: attachment; name=file; filename=#{'long' * 100}\r
\r
contents\r
--AaB03x--\r
    EOF

    options = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data)
    }
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Utils::Multipart.parse_multipart(env)

    params["file"][:filename].should.equal('long' * 100)
  end

  should "prevents CRLF injection in parameter values via obs-fold" do
    data = <<-EOF.dup
--AaB03x\r
Content-Disposition: form-data; name="upload"; filename="test\r
\t.txt"\r
Content-Type: application/octet-stream;\r
 name="file.php"\r
\r
<?php eval($_POST['x']); ?>\r
--AaB03x--\r
    EOF

    options = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data)
    }
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Multipart.parse_multipart(env)
    params["upload"][:filename].should.equal "test\t.txt"
    params["upload"][:type].should.equal 'application/octet-stream; name="file.php"'
  end

  # Rails LTS: our earlier fix unfolded only the content type and filename
  should "prevents CRLF injection in field names via obs-fold" do
    data = <<-EOF.dup
--AaB03x\r
Content-Disposition: form-data; name="a\r
 b"\r
\r
x\r
--AaB03x--\r
    EOF

    options = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data)
    }
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Multipart.parse_multipart(env)
    params.keys.should.equal ["a b"]
  end

  # Rails LTS: our earlier fix unfolded only the content type and filename
  should "prevents CRLF injection in Content-ID field names via obs-fold" do
    data = <<-EOF.dup
--AaB03x\r
Content-Type: text/plain\r
Content-ID: a\r
 b\r
\r
x\r
--AaB03x--\r
    EOF

    options = {
      "CONTENT_TYPE" => "multipart/related; boundary=AaB03x",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data)
    }
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Multipart.parse_multipart(env)
    params.keys.should.equal ["a b"]
  end

  # Rails LTS: Rack 1.x does not fall back to the content type as name, but
  # cuts the name off at the line break
  should "prevents CRLF injection in parameter names via a line break inside a quoted name" do
    data = <<-EOF.dup
--AaB03x\r
Content-Disposition: form-data; name="injected\r
b"\r
\r
payload\r
--AaB03x--\r
    EOF

    options = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data)
    }
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Multipart.parse_multipart(env)
    params.keys.should.equal ["injected"]
    params["injected"].should.equal "payload"
  end

  # Rails LTS: without a second part that has no name, since Rack 1.x has no
  # content type fallback for those
  should "prevents CR injection in content type via a bare CR in Content-Type" do
    data = <<-EOF.dup
--AaB03x\r
Content-Disposition: form-data; name="upload"; filename="test.txt"\r
Content-Type: text/plain\rX-Injected: 1\r
\r
payload\r
--AaB03x--\r
    EOF

    options = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data)
    }
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Multipart.parse_multipart(env)
    params.keys.should.equal ["upload"]
    params["upload"][:type].should.equal "text/plain"
  end

  should "prevents LF injection in filenames via a bare LF inside a quoted filename" do
    data = <<-EOF.dup
--AaB03x\r
Content-Disposition: form-data; name="upload"; filename="test\n.txt"\r
Content-Type: text/plain\r
\r
payload\r
--AaB03x--\r
    EOF

    options = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data)
    }
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Multipart.parse_multipart(env)
    # The quoted filename is rejected, so the part is treated as a plain field.
    params.keys.should.equal ["upload"]
    params["upload"].should.equal "payload"
  end

  should "prevents CRLF injection in filenames via a CRLF inside a quoted filename" do
    data = <<-EOF.dup
--AaB03x\r
Content-Disposition: form-data; name="upload"; filename="test\r
.txt"\r
Content-Type: text/plain\r
\r
payload\r
--AaB03x--\r
    EOF

    options = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data)
    }
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Multipart.parse_multipart(env)
    # The quoted filename is rejected, so the part is treated as a plain field.
    params.keys.should.equal ["upload"]
    params["upload"].should.equal "payload"
  end

  # Rails LTS: RFC2183 (and with it DISPPARM) only matches a Content-Disposition
  # line that ends in a bare LF; a CRLF-terminated one goes through BROKEN
  should "prevents CR injection in filenames via a bare CR inside a quoted filename on an LF-terminated line" do
    data = <<-EOF.dup
--AaB03x\r
Content-Disposition: form-data; name="upload"; filename="a\rb"
Content-Type: text/plain\r
\r
payload\r
--AaB03x--\r
    EOF

    options = {
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data)
    }
    env = Rack::MockRequest.env_for("/", options)
    params = Rack::Multipart.parse_multipart(env)
    # The quoted filename is rejected, so the part is treated as a plain field.
    params.keys.should.equal ["upload"]
    params["upload"].should.equal "payload"
  end

  def multipart_env_with_content_disposition(content_disposition)
    data = "--AaB03x\r\n#{content_disposition}\r\n\r\ncontents\r\n--AaB03x--\r\n"
    Rack::MockRequest.env_for("/",
      "CONTENT_TYPE" => "multipart/form-data; boundary=AaB03x",
      "CONTENT_LENGTH" => data.length.to_s,
      :input => StringIO.new(data))
  end

  should "parse filename from a Content-Disposition header that is not RFC2183 compliant" do
    env = multipart_env_with_content_disposition('Content-Disposition: form-data; name="files"; filename="x.txt"; foo')
    params = Rack::Multipart.parse_multipart(env)
    params["files"][:filename].should.equal "x.txt"
  end

  should "parse long Content-Disposition headers without a parameter in linear time" do
    ["Content-Disposition: " + "a" * 60000, "Content-Disposition: a" + " " * 60000].each do |content_disposition|
      env = multipart_env_with_content_disposition(content_disposition)
      started = Time.now
      Rack::Multipart.parse_multipart(env)
      (Time.now - started).should.be < 1
    end
  end
end
