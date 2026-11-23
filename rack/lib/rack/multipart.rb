module Rack
  # A multipart form data parser, adapted from IOWA.
  #
  # Usually, Rack::Request#POST takes care of calling this.
  module Multipart
    autoload :UploadedFile, 'rack/multipart/uploaded_file'
    autoload :Parser, 'rack/multipart/parser'
    autoload :Generator, 'rack/multipart/generator'

    EOL = "\r\n"
    FWS = /[ \t]+(?:\r\n[ \t]+)?/ # whitespace with optional folding
    HEADER_VALUE = "(?:[^\r\n]|\r\n[ \t])*" # anything but a non-folding CRLF
    MULTIPART_BOUNDARY = "AaB03x"
    MULTIPART = %r|\Amultipart/.*?boundary(\s*)=\"?([^\";,]+)\"?|ni
    TOKEN = /[^\s()<>,;:\\"\/\[\]?=]+/
    # Rails LTS: atomic groups, so that BROKEN does not backtrack quadratically
    # into TOKEN and the trailing whitespace when the header contains no ";".
    CONDISP = /Content-Disposition:(?>\s*)(?>#{TOKEN})(?>\s*)/i
    # Rails LTS: quoted strings may not contain a raw CR or LF. Folded header lines are
    # unfolded before matching, so any remaining line break is a header terminator.
    # Rails LTS: the trailing [ \t]*\r? lets RFC2183 match a header line ending in CRLF.
    # Without it, every filename fell through to the greedy BROKEN. Upstream Rack 2.2
    # uses \s*, which can also run on into the next header line.
    DISPPARM = /;\s*(#{TOKEN})=("(?:\\"|[^"\r\n])*"|#{TOKEN})[ \t]*\r?/
    RFC2183 = /^#{CONDISP}(#{DISPPARM})+$/i
    VALUE = /"(?:\\"|[^"\r\n])*"|#{TOKEN}/
    BROKEN = /^#{CONDISP}.*;\s*filename=(#{VALUE})/i

    MULTIPART_CONTENT_TYPE = /^Content-Type:#{FWS}?(#{HEADER_VALUE})/ni
    MULTIPART_CONTENT_DISPOSITION = /^Content-Disposition:#{FWS}?(#{HEADER_VALUE})/ni
    MULTIPART_CONTENT_ID = /^Content-ID:#{FWS}?(#{HEADER_VALUE})/ni

    MULTIPART_CONTENT_DISPOSITION_NAME = /;\s+name="?([^\";]*)"?/ni

    class << self
      def parse_multipart(env)
        Parser.new(env).parse
      end

      def build_multipart(params, first = true)
        Generator.new(params, first).dump
      end
    end

  end
end
