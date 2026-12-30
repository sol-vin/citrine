# Generic fixed-capacity circular buffer (exercises Crystal generics with zero steady-state heap growth).

module WindmillSim
  class RingHistory(T)
    getter capacity : Int32
    getter count : Int32

    @buffer : Array(T)
    @head : Int32

    def initialize(@capacity : Int32, initial : T)
      @buffer = Array(T).new(@capacity)
      i = 0
      while i < @capacity
        @buffer << initial
        i += 1
      end
      @head = 0
      @count = 0
    end

    def push(value : T)
      @buffer[@head] = value
      @head = (@head + 1) % @capacity
      @count += 1 if @count < @capacity
    end

    def latest : T
      idx = (@head - 1 + @capacity) % @capacity
      @buffer[idx]
    end

    def at(index : Int32) : T
      @buffer[index % @capacity]
    end
  end
end
