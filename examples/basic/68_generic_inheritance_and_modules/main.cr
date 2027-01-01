# ==============================================================================
# Basic 68 — Generic Inheritance, Abstract Bases & Generic Modules
# Section 10: Generics, Advanced Idioms & DSLs (Console-Only)
# ==============================================================================
# Demonstrates parametric `module M(T)` mixins, `abstract class Base(T)`,
# generic-to-generic inheritance (`class Sub(T) < Base(T)`), concrete generic
# specialization (`class ScoreRepo < MemoryRepo(Int32)`), `super`, and `is_a?`.

module Summarizable(T)
  def summary_line : String
    "#{summary_tag}[count=#{items_snapshot.size}, first=#{first_or_default}]"
  end
end

abstract class Repository(T)
  abstract def store(item : T) : Nil
  abstract def items_snapshot : Array(T)
  abstract def first_or_default : T

  def total_stored : Int32
    items_snapshot.size
  end
end

class MemoryRepo(T) < Repository(T)
  include Summarizable(T)

  getter label : String

  def initialize(@label : String, @fallback : T)
    @items = [] of T
  end

  def summary_tag : String
    @label
  end

  def store(item : T) : Nil
    @items << item
  end

  def items_snapshot : Array(T)
    @items
  end

  def first_or_default : T
    @items.empty? ? @fallback : @items[0]
  end
end

class ScoreRepo < MemoryRepo(Int32)
  def initialize(label : String)
    super(label, 0)
  end

  def store(item : Int32) : Nil
    # Clamp negative scores to zero before delegating to generic `super`
    clamped = item < 0 ? 0 : item
    super(clamped)
  end

  def high_score : Int32
    best = 0
    items_snapshot.each do |s|
      best = s if s > best
    end
    best
  end
end

scores = ScoreRepo.new("arcade_scores")
scores.store(1200)
scores.store(-50)
scores.store(4850)

names = MemoryRepo(String).new("pilot_callsigns", "NONE")
names.store("Valkyrie")
names.store("Cipher")

puts "[68_generic_inheritance_and_modules] scores=#{scores.summary_line} high=#{scores.high_score}"
puts "[68_generic_inheritance_and_modules] names=#{names.summary_line} total=#{names.total_stored}"
puts "[68_generic_inheritance_and_modules] is_a_repo=#{scores.is_a?(Repository(Int32))} is_a_mod=#{scores.is_a?(Summarizable(Int32))}"
