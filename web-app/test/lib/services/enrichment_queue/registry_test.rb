require "test_helper"

module Services
  module EnrichmentQueue
    class RegistryTest < ActiveSupport::TestCase
      SAMPLE_ATTRIBUTES = {"Books::Book" => {title: "Priority Sample"}, "Books::Author" => {name: "Priority Sample"}}.freeze

      test "fetch finds a type by kind and raises on an unknown one" do
        Registry.stubs(:types).returns([EnrichmentQueueTestType])
        assert_equal EnrichmentQueueTestType, Registry.fetch("books.test_type")
        assert_raises(Registry::UnknownKind) { Registry.fetch("books.nope") }
      end

      test "for_domain and find scope by domain and slug" do
        Registry.stubs(:types).returns([EnrichmentQueueTestType])
        assert_equal [EnrichmentQueueTestType], Registry.for_domain("books")
        assert_empty Registry.for_domain("music")
        assert_equal EnrichmentQueueTestType, Registry.find(domain: "books", slug: "test_type")
        assert_nil Registry.find(domain: "books", slug: "nope")
      end

      test "every registered type answers the whole interface" do
        assert_operator Registry.types.size, :>=, 6
        assert_empty %w[books.author_facts books.book_facts books.categories books.origin books.fact_check books.cover] - Registry.types.map(&:kind)
        Registry.types.each do |type|
          assert_match ::Enrichment::KIND_FORMAT, type.kind
          assert_kind_of Integer, type.version
          assert type.label.present?
          assert_kind_of Hash, type.answer_schema
          assert_equal type.answer_schema, type.reference["answer_schema"]
          assert_operator type.target_class, :<, ApplicationRecord
          assert_kind_of String, type.priority_sql
          assert type.priority_sql.present?
          assert_kind_of Integer, type.priority_for(type.target_class.first || type.target_class.create!(**SAMPLE_ATTRIBUTES.fetch(type.target_class.name)))
        end
      end

      test "find resolves the author facts type by slug" do
        assert_equal Services::Books::QueueTypes::AuthorFacts, Registry.find(domain: "books", slug: "author_facts")
      end

      test "find resolves the book facts type by slug" do
        assert_equal Services::Books::QueueTypes::BookFacts, Registry.find(domain: "books", slug: "book_facts")
      end

      test "priority_for is not implemented on the base type" do
        assert_raises(NotImplementedError) { Class.new(Type).priority_for(nil) }
      end

      test "fetch finds the fact check type, which alone reports admin changes" do
        assert_equal Services::Books::QueueTypes::FactCheck, Registry.fetch("books.fact_check")
        assert_equal ["books.fact_check"], Registry.types.select(&:admin_changes?).map(&:kind)
        assert_not Type.admin_changes?
      end

      test "domain and slug derive from kind" do
        assert_equal "books", EnrichmentQueueTestType.domain
        assert_equal "test_type", EnrichmentQueueTestType.slug
      end

      test "a type that defines nothing raises NotImplementedError" do
        assert_raises(NotImplementedError) { Class.new(Type).kind }
      end

      test "prompt_locals defaults to an empty hash" do
        assert_equal({}, EnrichmentQueueTestType.prompt_locals)
      end
    end
  end
end
