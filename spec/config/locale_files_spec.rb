require "rails_helper"

RSpec.describe "Locale files" do
  # "nav.contacts" => "Contacts"
  def texts(tree, prefix = nil)
    tree.each_with_object({}) do |(key, value), found|
      path = [prefix, key].compact.join(".")
      value.is_a?(Hash) ? found.merge!(texts(value, path)) : found[path] = value
    end
  end

  def texts_in(file, language)
    tree = YAML.safe_load_file(file)
    expect(tree.keys).to eq([language]), "#{file} must hold #{language} texts only"
    texts(tree[language])
  end

  # The singular may spell the number out ("un contatto").
  def variables(path, text)
    names = text.to_s.scan(/%\{(\w+)\}/).flatten.uniq.sort
    path.match?(/\.(zero|one)\z/) ? names - ["count"] : names
  end

  def differing_variables(english, italian)
    (english.keys & italian.keys).reject { |path| variables(path, english[path]) == variables(path, italian[path]) }
  end

  root = Rails.root.join("config/locales")
  names = Dir[root.join("**/*.{en,it}.yml")].map { |file| file.delete_prefix("#{root}/").sub(/\.(en|it)\.yml\z/, "") }.uniq.sort

  names.each do |name|
    it "says the same in both languages in #{name}" do
      english = texts_in(root.join("#{name}.en.yml"), "en")
      italian = texts_in(root.join("#{name}.it.yml"), "it")

      expect(italian.keys).to match_array(english.keys)
      expect(differing_variables(english, italian)).to be_empty
    end
  end

  it "has an Italian text for every English one of Rails and of en.yml" do
    rails_files = I18n.load_path.map(&:to_s).grep(%r{/(?:active|action)[^/]*/lib/[^/]+/locale/en\.yml\z})
    expect(rails_files.size).to be >= 4

    english = [*rails_files, root.join("en.yml")].map { |file| texts_in(file, "en") }.reduce(:merge)
    italian = texts_in(root.join("it.yml"), "it")
    # Italian numerals above a thousand have a plural where English has none.
    known = italian.keys | italian.keys.map { |path| path.sub(/\.(one|other)\z/, "") }

    expect(english.keys - known).to be_empty
    expect(differing_variables(english, italian)).to be_empty
  end
end
