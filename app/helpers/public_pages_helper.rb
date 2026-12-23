# Frames around the text of a page. Helpers, not partial layouts: in the block of
# a layout, t(".title") would look for the texts of the layout.
module PublicPagesHelper
  def book_sheet(title, &block)
    render "shared/book_sheet", title: title, content: capture(&block)
  end

  def legal_page(page, sections, &block)
    render "pages/legal", page: page, sections: sections, content: capture(&block)
  end
end
