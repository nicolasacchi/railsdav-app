module CardDav
  module Handlers
    class OptionsHandler
      include ResponseHelper

      ALLOWED_METHODS = "OPTIONS, GET, HEAD, PUT, DELETE, PROPFIND, PROPPATCH, REPORT, MKCOL".freeze
      # No class 2: that would promise LOCK, which this server answers with 405.
      DAV_COMPLIANCE = "1, 3, addressbook".freeze

      def call(context)
        empty_response(200, {
          "Allow" => ALLOWED_METHODS,
          "DAV" => DAV_COMPLIANCE
        })
      end
    end
  end
end
