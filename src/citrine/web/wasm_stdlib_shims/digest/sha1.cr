require "digest/digest"

{% if flag?(:without_openssl) %}
  require "crystal/digest/sha1"

  class Digest::SHA1 < ::Crystal::Digest::SHA1
    extend ::Digest::ClassMethods

    protected def copy_from_sha1(other : SHA1)
      @intermediate_hash = other.@intermediate_hash
      @length_low = other.@length_low
      @length_high = other.@length_high
      @message_block_index = other.@message_block_index
      @message_block = other.@message_block
      @finished = other.@finished
    end

    def dup : SHA1
      c = SHA1.new
      c.copy_from_sha1(self)
      c
    end
  end
{% else %}
  require "openssl/digest"

  class Digest::SHA1 < ::OpenSSL::Digest
    extend ClassMethods

    def initialize
      super("SHA1")
    end

    protected def initialize(ctx : LibCrypto::EVP_MD_CTX)
      super("SHA1", ctx)
    end

    def dup
      self.class.new(dup_ctx)
    end
  end
{% end %}
