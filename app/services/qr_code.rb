require "rqrcode_core"

# A text as a QR code: an inline SVG, black on white in dark mode too, because
# many cameras do not read a light code on a dark ground.
module QrCode
  # What fits into version 10. Larger codes are hard to scan from a screen and
  # slow to compute.
  MAX_BYTES = 270
  # The empty border every reader expects, in modules.
  QUIET_ZONE = 4

  class TooLong < StandardError; end

  def self.svg(text, label: nil)
    raise TooLong, "#{text.bytesize} bytes" if text.bytesize > MAX_BYTES

    # The lowest error correction: a screen has no scratches, and the fewer
    # modules there are, the larger each one is.
    modules = RQRCodeCore::QRCode.new(text, level: :l).modules
    size = modules.size + (2 * QUIET_ZONE)
    described = label ? %( aria-label="#{ERB::Util.html_escape(label)}") : ""

    <<~SVG.delete("\n").html_safe
      <svg xmlns="http://www.w3.org/2000/svg" class="qr-code" viewBox="0 0 #{size} #{size}" width="256" height="256"
       shape-rendering="crispEdges" role="img"#{described}>
      <rect width="#{size}" height="#{size}" fill="#fff"/><path fill="#000" d="#{path(modules)}"/></svg>
    SVG
  end

  # One rectangle for each run of dark modules in a row.
  def self.path(modules)
    modules.each_with_index.flat_map do |row, y|
      x = QUIET_ZONE
      row.chunk_while { |left, right| left == right }.filter_map do |run|
        start = x
        x += run.size
        "M#{start} #{y + QUIET_ZONE}h#{run.size}v1h-#{run.size}z" if run.first
      end
    end.join
  end
  private_class_method :path
end
