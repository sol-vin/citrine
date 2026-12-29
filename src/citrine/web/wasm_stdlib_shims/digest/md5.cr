require "digest/digest"

{% if flag?(:without_openssl) %}
  require "crystal/digest/md5"

  class Digest::MD5 < ::Crystal::Digest::MD5
    extend ::Digest::ClassMethods

    protected def copy_from_md5(other : MD5)
      @i = other.@i
      @buf = other.@buf
      @in = other.@in
      @finished = other.@finished
    end

    def dup : MD5
      c = MD5.new
      c.copy_from_md5(self)
      c
    end
  end
{% else %}
  require "openssl/digest"

  class Digest::MD5 < ::OpenSSL::Digest
    extend ClassMethods

    def initialize
      super("MD5")
    end

    protected def initialize(ctx : LibCrypto::EVP_MD_CTX)
      super("MD5", ctx)
    end

    def dup
      self.class.new(dup_ctx)
    end
  end
{% end %}
