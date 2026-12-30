require "file_utils"

module Citrine
  module CLI
    class NewCommand
      def self.run(args : Array(String))
        project_name = args.first?
        unless project_name
          puts "Usage: citrine new <project_name>"
          exit(1)
        end

        if Dir.exists?(project_name)
          puts "Error: Directory '#{project_name}' already exists."
          exit(1)
        end

        Dir.mkdir_p(File.join(project_name, "src"))
        Dir.mkdir_p(File.join(project_name, "assets"))

        # Write template main.cr
        template = <<-CRYSTAL
        require "citrine"

        Citrine.init_window(640, 448, "#{project_name}")
        Citrine.set_target_fps(60)

        pos = Citrine::Vector2.new(300.0_f32, 204.0_f32)
        speed = 3.0_f32

        Citrine.main_loop do
          # DualShock 2 controller input (Port 0 / Player 1)
          if Citrine.button_down?(0, Citrine::Button::RIGHT)
            pos.x += speed
          elsif Citrine.button_down?(0, Citrine::Button::LEFT)
            pos.x -= speed
          end

          if Citrine.button_down?(0, Citrine::Button::DOWN)
            pos.y += speed
          elsif Citrine.button_down?(0, Citrine::Button::UP)
            pos.y -= speed
          end

          # Rendering
          Citrine.begin_drawing
          Citrine.clear_background(Citrine::Color::BLACK)

          Citrine.draw_rectangle(pos.x, pos.y, 40, 40, Citrine::Color::RED)
          Citrine.draw_text("Welcome to #{project_name} on PS2!", 20, 20, 16, Citrine::Color::GOLD)

          Citrine.end_drawing
        end

        Citrine.close_window
        CRYSTAL

        File.write(File.join(project_name, "src", "main.cr"), template)

        puts "[Citrine] Created new PS2 game project '#{project_name}'!"
        puts "To start developing:"
        puts "  cd #{project_name}"
        puts "  citrine run src/main.cr --watch"
      end
    end
  end
end
