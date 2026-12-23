module QrHelper
  # +label+ says what the code is for, to somebody who cannot see it.
  def qr_code(text, label:)
    QrCode.svg(text, label: label)
  end
end
