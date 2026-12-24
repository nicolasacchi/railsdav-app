# Before an address book is deleted: what its part of the trash holds, and the
# contacts that are still in it, become versions of another book of the same user,
# from where they can be restored for as long as any deleted contact.
#
# In SQL, because 10,000 cards with their pictures would take a minute one by one,
# and a phone that deletes the book waits for the answer. The details are those
# that ContactVersioning writes for a single contact; the spec compares the two.
class ContactVersion
  class BookHandover
    # Columns that a restored row gets anew.
    NOT_KEPT = %w[contact_id].freeze

    def self.call(book, to:, operation:)
      new(book, to, operation).call
    end

    def initialize(book, to, operation)
      @book = book
      @to = to
      @operation = operation
    end

    # Encrypted versions stay behind and go with the book: restoring one would make
    # the other book an encrypted one.
    def call
      ContactVersion.transaction do
        make_room
        hand_over_versions
        keep_contacts
      end
    end

    private

    # See ContactVersion.drop_oldest. Every contact is about to get one more.
    def make_room
      run(<<~SQL)
        DELETE FROM contact_versions WHERE id IN (
          SELECT id FROM (
            SELECT id, contact_id, ROW_NUMBER() OVER (PARTITION BY contact_id ORDER BY id DESC) AS place
            FROM contact_versions WHERE addressbook_id = :from
          ) WHERE place >= :kept AND contact_id IN (SELECT id FROM contacts WHERE addressbook_id = :from)
        )
      SQL
    end

    # One that came from yet another deleted book still belongs to that one.
    def hand_over_versions
      run(<<~SQL)
        UPDATE contact_versions
        SET addressbook_id = :to,
            details = CASE WHEN json_extract(details, '$.book') IS NULL
                           THEN json_set(COALESCE(details, '{}'), '$.book', json(:book)) ELSE details END
        WHERE addressbook_id = :from AND NOT encrypted
      SQL
    end

    # Group cards last: undoing starts with the newest, and a group that has its
    # card again takes its members in as they come back.
    def keep_contacts
      run(<<~SQL)
        INSERT INTO contact_versions
          (addressbook_id, contact_id, contact_operation_id, user_id, event, source, uri, uid, display_name, encrypted,
           vcard_data, details, created_at)
        SELECT :to, contacts.id, :operation, :user, 'deleted', :source, contacts.uri, contacts.uid, contacts.cached_display_name, 0,
          contacts.vcard_data,
          json_object(
            'book', json(:book),
            'call_screening_policy', contacts.call_screening_policy,
            'call_screening_policy_set_at', #{time("contacts.call_screening_policy_set_at")},
            'starred_at', #{time("contacts.starred_at")},
            'search_text', contacts.search_name_text || ' ' || contacts.search_content_text,
            'search_digits', contacts.search_phone_digits,
            'group_card', NULLIF(contacts.kind = 'group', 0),
            'groups', json((
              SELECT json_group_array(name) FROM (
                SELECT contact_groups.name FROM contact_group_memberships
                JOIN contact_groups ON contact_groups.id = contact_group_memberships.contact_group_id
                WHERE contact_group_memberships.contact_id = contacts.id ORDER BY contact_groups.name
              )
            )),
            'group_choice', (
              SELECT call_screening_policy FROM contact_groups
              WHERE group_contact_id = contacts.id AND call_screening_policy IS NOT NULL LIMIT 1
            ),
            'calls', json((
              SELECT NULLIF(json_group_array(json(call)), '[]') FROM (
                SELECT #{object_of(ContactCall, except: %w[id])} AS call FROM contact_calls
                WHERE contact_calls.contact_id = contacts.id ORDER BY contact_calls.id
              )
            )),
            'auto_contact', json((SELECT #{object_of(AutoContact)} FROM auto_contacts WHERE auto_contacts.contact_id = contacts.id)),
            'told_apart', json((
              SELECT NULLIF(json_group_array(partner), '[]') FROM (
                SELECT other_contact_id AS partner FROM duplicate_exclusions WHERE duplicate_exclusions.contact_id = contacts.id
                UNION SELECT duplicate_exclusions.contact_id FROM duplicate_exclusions WHERE other_contact_id = contacts.id
              )
            ))
          ),
          :now
        FROM contacts
        WHERE contacts.addressbook_id = :from AND NOT contacts.encrypted AND contacts.uid <> :bootstrap
        ORDER BY contacts.kind = 'group', contacts.id
      SQL
    end

    # A row of +model+ as JSON, the way Rails writes its attributes.
    def object_of(model, except: [])
      columns = model.columns.reject { |column| (NOT_KEPT + except).include?(column.name) }
      pairs = columns.map do |column|
        name = "#{model.table_name}.#{column.name}"
        value = { datetime: time(name), json: "json(#{name})" }.fetch(column.type, name)
        "'#{column.name}', #{value}"
      end
      "json_object(#{pairs.join(", ")})"
    end

    # Stored in UTC, which the text has to say.
    def time(column)
      "replace(#{column}, ' ', 'T') || 'Z'"
    end

    def run(sql)
      ContactVersion.connection.exec_update(ContactVersion.sanitize_sql([sql, binds]), "Address book handover")
    end

    def binds
      @binds ||= {
        from: @book.id, to: @to.id, operation: @operation.id, user: @operation.user_id, source: ContactHistory.source,
        kept: KEPT_PER_CONTACT, bootstrap: E2ee::Detection::BOOTSTRAP_UID, now: Time.current,
        book: former_book.to_json
      }
    end

    # With what it and its groups decided for calls: a caller blocked by one of them
    # must not come back let through.
    def former_book
      deciding = @book.contact_groups.with_call_choice.reject(&:server_managed?)
      choices = ContactGroup.choices_by_label(deciding.map { |group| [group.name, group.call_screening_policy] })
      { id: @book.id, name: @book.displayname, calls: @book.call_screening_policy, groups: choices }
    end
  end
end
