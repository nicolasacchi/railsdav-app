module ContactSearchNormalization
  def self.normalize(text)
    text.to_s.unicode_normalize(:nfkd).gsub(/\p{M}+/u, "").downcase.gsub(/[[:space:]]+/, " ").strip
  end

  def self.phone_digits(text)
    normalize(text).delete("^0-9")
  end
end
