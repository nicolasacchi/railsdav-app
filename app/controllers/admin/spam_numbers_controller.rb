module Admin
  class SpamNumbersController < BaseController
    PER_PAGE = 25
    SHOWN_UNREADABLE = 3

    before_action :set_spam_number, only: [ :show, :edit, :update, :destroy ]

    def index
      @q = params[:q].to_s.strip
      @sources = SpamNumber.group(:source).order(count_all: :desc).count
      @source = params[:source].presence_in(@sources.keys)

      numbers = matching(SpamNumber.recent)
      numbers = numbers.where(source: @source) if @source
      @pagy, @spam_numbers = pagy(numbers, limit: PER_PAGE)
    end

    def show
      # A single old report does not block any more: the number may have a new owner.
      @active = SpamNumber.active.exists?(@spam_number.id)
    end

    def new
      @spam_number = SpamNumber.new
    end

    def create
      return import_list(params[:bulk_phones].to_s) if params.key?(:bulk_phones)

      @spam_number = SpamNumber.new(create_params.merge(source: "manual", submitted_by_username: current_user.username))
      if @spam_number.save
        Rails.logger.info("[ADMIN] #{current_user.username} added spam_number phone=#{@spam_number.phone} id=#{@spam_number.id}")
        redirect_to admin_spam_number_path(@spam_number), notice: t(".created")
      else
        render :new, status: :unprocessable_content
      end
    end

    # The only thing to change is the note, on the page of the number itself.
    def edit
      redirect_to admin_spam_number_path(@spam_number)
    end

    def update
      # Phone and source are immutable post-create — only notes can be edited.
      @spam_number.update!(update_params)
      redirect_to admin_spam_number_path(@spam_number), notice: t(".updated")
    end

    def destroy
      Rails.logger.info("[ADMIN] #{current_user.username} deleted spam_number phone=#{@spam_number.phone} id=#{@spam_number.id}")
      @spam_number.destroy
      redirect_to admin_spam_numbers_path, notice: t(".removed", phone: helpers.phone_text(@spam_number.phone))
    end

    private

    def set_spam_number
      @spam_number = SpamNumber.find(params[:id])
    end

    # In the notes, or in the number however it is written: with spaces, with or
    # without the country's prefix.
    def matching(numbers)
      return numbers if @q.blank?

      found = numbers.where("notes LIKE ? ESCAPE '\\'", "%#{SpamNumber.sanitize_sql_like(@q)}%")
      digits = @q.delete("^0-9")
      return found if digits.empty? || @q.match?(/\p{L}/)

      found.or(numbers.where("phone LIKE ?", "%#{digits}%"))
    end

    def create_params
      params.require(:spam_number).permit(:phone, :notes)
    end

    def update_params
      params.require(:spam_number).permit(:notes)
    end

    # The pasted text comes back when there was no number in it at all.
    def import_list(text)
      result = bulk_upsert(text)
      if result[:added] + result[:updated] > 0
        return redirect_to admin_spam_numbers_path, notice: import_report(result)
      end

      @spam_number = SpamNumber.new
      @bulk_phones = text
      @bulk_error = t(text.blank? ? ".nothing_pasted" : ".nothing_readable")
      render :new, status: :unprocessable_content
    end

    def import_report(result)
      sentences = %i[added updated].filter_map do |outcome|
        t(".#{outcome}", count: result[outcome]) if result[outcome].positive?
      end
      unreadable = result[:unreadable]
      if unreadable.any?
        examples = unreadable.first(SHOWN_UNREADABLE).map { |token| token.truncate(30) }.join(", ")
        sentences << t(".unreadable", count: unreadable.size, examples: examples)
      end
      sentences.join(" ")
    end

    # A number on each line, or more of them separated by commas, semicolons or
    # spaces; "333 123 4567" alone on its line is one number. Each is normalized
    # and upserted as `source: "manual"`.
    def bulk_upsert(raw)
      added = updated = 0
      unreadable = []
      split_numbers(raw).each do |token|
        e164 = SpamNumber.normalize_e164(token)
        if e164.nil?
          unreadable << token
          next
        end
        before = SpamNumber.exists?(phone: e164)
        SpamNumber.upsert_report!(
          phone: e164, source: "manual",
          submitted_by_username: current_user.username
        )
        before ? updated += 1 : added += 1
      end
      Rails.logger.info("[ADMIN] #{current_user.username} bulk-imported spam_numbers added=#{added} updated=#{updated} invalid=#{unreadable.size}")
      { added: added, updated: updated, unreadable: unreadable }
    end

    # Words stand by themselves: read together with a number they would be
    # passed over without a word to the user.
    def split_numbers(raw)
      parts = raw.split(/[\r\n,;]+/).flat_map do |line|
        line.split.chunk_while { |left, right| "#{left}#{right}".match?(/\A\P{L}*\z/) }.to_a
      end
      parts.flat_map do |tokens|
        together = tokens.join(" ")
        SpamNumber.normalize_e164(together) ? [ together ] : tokens
      end
    end
  end
end
