require 'strscan'
require 'rack/utils'

module Rack
  module Multipart
    class MultipartLimitError < Errno::EMFILE; end
    class MultipartTotalPartLimitError < StandardError; end

    class Parser
      BUFSIZE = 16384
      MIME_HEADER_BYTESIZE_LIMIT = 64 * 1024

      # Rails LTS: Backport of rack/rack@6cce362d (GHSA-r243-pfwh-7rpx), which
      # replaced the MULTIPART regexp with this parser in Rack 2.2.26.
      # Adapted for Ruby 1.8.7: no String#b or Regexp#match?, and "#" is
      # escaped in the token character classes.
      #
      # Parse the boundary parameter from a multipart content type, following
      # the media type grammar in RFC 9110 Section 8.3.1:
      #
      #   media-type = type "/" subtype parameters
      #   parameters = *( OWS ";" OWS [ parameter ] )
      #   parameter  = parameter-name "=" parameter-value
      #   parameter-value = ( token / quoted-string )
      #
      # Returns nil if the content type is not multipart or has no boundary
      # parameter. Raises EOFError if the parameters are malformed, the boundary
      # is empty, or there is more than one boundary parameter.
      def self.parse_boundary(content_type)
        return unless content_type && content_type =~ /\Amultipart\//ni

        content_type = content_type.dup
        content_type.force_encoding(Encoding::BINARY) if content_type.respond_to?(:force_encoding)
        scanner = StringScanner.new(content_type)
        return unless scanner.skip(/multipart\/[!\#$%&'*+\-.^_`|~0-9A-Za-z]+/ni)

        boundary = nil
        boundary_seen = false
        ows = /[ \t]*/n
        # From RFC 9110 Section 5.6.2
        token = /[!\#$%&'*+\-.^_`|~0-9A-Za-z]+/n

        loop do
          scanner.skip(ows)
          break if scanner.eos?

          unless scanner.skip(/;/n)
            raise EOFError, "invalid parameters in multipart content type"
          end

          scanner.skip(ows)
          # Empty parameter, such as in "a=b;;c=d" or a trailing ";".
          next unless name = scanner.scan(token)
          is_boundary = name.casecmp("boundary") == 0
          # RFC 2231 forms such as boundary*, boundary*0, or boundary*0*. Rack
          # does not use them, but some parsers (for example Go's
          # mime.ParseMediaType) prefer them over a plain boundary parameter,
          # so treat them as boundary parameters when checking for duplicates.
          is_rfc2231_boundary = !is_boundary && name =~ /\Aboundary\*/ni

          unless scanner.skip(/=/n)
            if is_boundary && scanner.match?(/\s+=/n)
              raise EOFError, "whitespace between boundary parameter name and equal sign"
            end
            raise EOFError, "invalid parameter in multipart content type"
          end

          if scanner.scan(/"((?:[\t \x21\x23-\x5B\x5D-\x7E\x80-\xFF]|\\[\t \x21-\x7E\x80-\xFF])*)"/n)
            value = scanner[1]
            value.gsub!(/\\(.)/mn, '\1')
          elsif !(value = scanner.scan(token))
            raise EOFError, "invalid parameter value in multipart content type"
          end

          next unless is_boundary || is_rfc2231_boundary

          if boundary_seen
            raise EOFError, "multiple boundary parameters found in multipart content type"
          end
          boundary_seen = true

          next unless is_boundary

          if value.empty?
            raise EOFError, "empty boundary in multipart content type"
          end

          boundary = value
        end

        boundary
      end

      def initialize(env)
        @env = env
      end

      def parse
        return nil unless setup_parse

        fast_forward_to_first_boundary

        opened_files = 0
        parts = 0
        loop do
          head, filename, content_type, name, body =
            get_current_head_and_filename_and_content_type_and_name_and_body

          if Utils.multipart_part_limit > 0
            opened_files += 1 if filename
            if opened_files >= Utils.multipart_part_limit
              close_tempfiles
              raise MultipartLimitError, 'Maximum file multiparts in content reached'
            end
          end

          if Utils.multipart_total_part_limit > 0
            parts += 1
            if parts >= Utils.multipart_total_part_limit
              close_tempfiles
              raise MultipartTotalPartLimitError, 'Maximum total multiparts in content reached'
            end
          end

          # Save the rest.
          if i = @buf.index(rx)
            body << @buf.slice!(0, i)
            update_retained_size(i) unless filename
            @buf.slice!(0, @boundary_size+2)

            @content_length = -1  if $1 == "--"
          end

          filename, data = get_data(filename, body, content_type, name, head)

          Utils.normalize_params(@params, name, data) unless data.nil?

          # break if we're at the end of a buffer, but not if it is the end of a field
          break if (@buf.empty? && $1 != EOL) || @content_length == -1
        end

        @io.rewind

        @params.to_params_hash
      end

      private
      def setup_parse
        boundary = self.class.parse_boundary(@env['CONTENT_TYPE'])
        return false unless boundary

        @boundary = "--#{boundary}"

        @buf = ""
        @params = Utils::KeySpaceConstrainedParams.new

        @io = @env['rack.input']
        @io.rewind

        @boundary_size = Utils.bytesize(@boundary) + EOL.size

        if @content_length = @env['CONTENT_LENGTH']
          @content_length = @content_length.to_i
          @content_length -= @boundary_size
        end

        if Utils.multipart_parser_bytesize_limit > 0 && @content_length && @content_length > Utils.multipart_parser_bytesize_limit
          raise EOFError, "multipart Content-Length #{@content_length} exceeds limit of #{Utils.multipart_parser_bytesize_limit} bytes"
        end

        @retained_size = 0
        @total_bytes_read = Utils.multipart_parser_bytesize_limit > 0 ? 0 : nil
        true
      end

      def full_boundary
        @boundary + EOL
      end

      def rx
        @rx ||= /(?:#{EOL})?#{Regexp.quote(@boundary)}(#{EOL}|--)/n
      end

      # Rails LTS: Limit the total preamble size (CVE-2025-61770). Upstream
      # Rack 2.2.19 checks 16 KB, but only after its first read of 1 MB, so
      # its effective limit is max(16 KB, 1 MB buffer). We read in smaller
      # chunks and limit the preamble to 1 MB directly. We search the buffer
      # for the boundary line instead of removing each line with gsub!, which
      # copied the rest of the buffer per line: 1 MB of empty lines now takes
      # a few milliseconds, not ~2 s.
      BOUNDARY_START_LIMIT = 1024 * 1024

      def fast_forward_to_first_boundary
        boundary_line = full_boundary
        preamble_size = 0
        loop do
          content = @io.read(BUFSIZE)
          raise EOFError, "bad content body" unless content
          check_bytes_read(content)
          @buf << content

          # @buf always starts at the beginning of a line.
          pos = 0
          while i = @buf.index(boundary_line, pos)
            if i == 0 || @buf[i - 1, 1] == "\n"
              raise EOFError, "multipart boundary not found within limit" if preamble_size + Utils.bytesize(@buf[0, i]) > BOUNDARY_START_LIMIT
              @buf.slice!(0, i + boundary_line.size)
              return
            end
            pos = i + 1
          end
          if eol = @buf.rindex("\n")
            preamble_size += Utils.bytesize(@buf.slice!(0, eol + 1))
            raise EOFError, "multipart boundary not found within limit" if preamble_size > BOUNDARY_START_LIMIT
          end

          raise EOFError, "multipart boundary not found within limit" if Utils.bytesize(@buf) >= BUFSIZE
        end
      end

      # CVE-2026-26962
      OBS_UNFOLD = /\r\n([ \t])/
      private_constant :OBS_UNFOLD if RUBY_VERSION >= "1.9.3"

      def get_current_head_and_filename_and_content_type_and_name_and_body
        head = nil
        body = ''
        filename = content_type = name = nil
        content = nil

        until head && @buf =~ rx
          if !head && i = @buf.index(EOL+EOL)
            head = @buf.slice!(0, i+2) # First \r\n

            @buf.slice!(0, 2)          # Second \r\n

            update_retained_size(head.bytesize)
            # Rails LTS: Implement OBS unfolding (RFC 5322 Section 2.2.3) once,
            # on a copy, before content type, name and filename are extracted
            # by regex. The raw head is kept for :head.
            unfolded_head = head.gsub(OBS_UNFOLD, '\1')
            content_type = unfolded_head[MULTIPART_CONTENT_TYPE, 1]

            name = get_name(unfolded_head)

            filename = get_filename(unfolded_head)

            if filename
              body = Tempfile.new("RackMultipart")
              (@env['rack.tempfiles'] ||= []) << body
              body.binmode  if body.respond_to?(:binmode)
            end

            next
          end

          # Save the read body part.
          size_to_read = @buf.size - (@boundary_size+4)
          if head && size_to_read > 0
            body << @buf.slice!(0, size_to_read)
            update_retained_size(size_to_read) unless filename
          end

          content = @io.read(@content_length && BUFSIZE >= @content_length ? @content_length : BUFSIZE)
          raise EOFError, "bad content body"  if content.nil? || content.empty?
          check_bytes_read(content)

          @buf << content

          raise EOFError, "multipart mime part header too large" if @buf.size > MIME_HEADER_BYTESIZE_LIMIT

          @content_length -= content.size if @content_length
        end

        [head, filename, content_type, name, body]
      end

      def get_name(head)
        name = if (disposition_value = head[MULTIPART_CONTENT_DISPOSITION, 1])
          disposition_value[MULTIPART_CONTENT_DISPOSITION_NAME, 1]
        end
        name || head[MULTIPART_CONTENT_ID, 1]
      end

      def get_filename(head)
        filename = nil
        # Rails LTS: use explicit MatchData instead of $~ / $& / $1 set implicitly by =~.
        if (disposition = RFC2183.match(head))
          # Rails LTS: scan only the Content-Disposition line RFC2183 matched, not other
          # header lines, and compare parameter names case-insensitively, as BROKEN does.
          filename = Hash[disposition[0].scan(DISPPARM).map { |k, v| [k.downcase, v] }]['filename']
          filename = $1 if filename and filename =~ /^"(.*)"$/
        elsif (broken = BROKEN.match(head))
          filename = broken[1]
          filename = $1 if filename =~ /^"(.*)"$/
        end

        if filename && filename.scan(/%.?.?/).all? { |s| s =~ /%[0-9a-fA-F]{2}/ }
          filename = Utils.unescape(filename)
        end
        if filename && filename !~ /\\[^\\"]/
          filename = filename.gsub(/\\(.)/, '\1')
        end
        filename
      end

      def close_tempfiles
        (@env['rack.tempfiles'] || []).each(&:close!)
      end

      def get_data(filename, body, content_type, name, head)
        data = nil
        if filename == ""
          # filename is blank which means no file has been selected
          return data
        elsif filename
          body.rewind

          # Take the basename of the upload's original filename.
          # This handles the full Windows paths given by Internet Explorer
          # (and perhaps other broken user agents) without affecting
          # those which give the lone filename.
          filename = filename.split(/[\/\\]/).last

          data = {:filename => filename, :type => content_type,
                  :name => name, :tempfile => body, :head => head}
        elsif !filename && content_type && body.is_a?(IO)
          body.rewind

          # Generic multipart cases, not coming from a form
          data = {:type => content_type,
                  :name => name, :tempfile => body, :head => head}
        else
          data = body
        end

        [filename, data]
      end

      def check_bytes_read(content)
        return unless @total_bytes_read
        @total_bytes_read += content.bytesize
        if @total_bytes_read > Utils.multipart_parser_bytesize_limit
          raise EOFError, "multipart upload exceeds limit of #{Utils.multipart_parser_bytesize_limit} bytes"
        end
      end

      def update_retained_size(size)
        @retained_size += size
        if @retained_size > Utils.buffered_upload_bytesize_limit
          raise EOFError, "multipart data over retained size limit"
        end
      end
    end
  end
end
