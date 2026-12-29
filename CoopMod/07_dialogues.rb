# encoding: utf-8
#==============================================================================
# ■ CoopMod/07_dialogues.rb — Общие диалоги NPC (субтитры, выборы, история)
#==============================================================================

module Coop
  module Dialogues
    @history = []
    @current = nil
    @sprite = nil
    @dirty = false
    @suppress_send = false
    @last_pos_y = nil

    def self.history; @history; end
    def self.suppress_send?; @suppress_send; end

    def self.clear_current
      @current = nil
      @dirty = true
      @sprite.visible = false if @sprite && !@sprite.disposed?
    end

    def self.without_send
      prev = @suppress_send
      @suppress_send = true
      yield
    ensure
      @suppress_send = prev
    end

    def self.clean_line(raw)
      s = raw.to_s.dup
      s.force_encoding("UTF-8")
      s.gsub!(/\\V\[(\d+)\]/i) { $game_variables ? $game_variables[$1.to_i].to_s : "" }
      s.gsub!(/\\N\[(\d+)\]/i) {
        aid = $1.to_i
        ($game_actors && $game_actors[aid]) ? $game_actors[aid].name.to_s : ""
      }
      s.gsub!(/\\P\[(\d+)\]/i) {
        idx = [$1.to_i - 1, 0].max
        ($game_party && $game_party.members[idx]) ? $game_party.members[idx].name.to_s : ""
      }
      s.gsub!(/\\G/i) { Vocab::currency_unit.to_s }
      # Выделяем явный тег имени, если он есть, и убираем служебные коды
      s.gsub!(/\\N<([^>]+)>/i) { "[#{$1}] " }
      s.gsub!(/\\[CNIV]\[\d+\]/i, "")
      s.gsub!(/\\[\.\|\!\$\>\<\^\{\}\\]/, "")
      s.gsub!("\f", "")
      s.strip
    end

    def self.push_history(entry_txt)
      @history.push(entry_txt)
      @history.shift while @history.size > 30
    end

    def self.show_subtitle(nick, face_name, face_index, lines)
      clean = (lines || []).collect { |l| l.to_s.strip }.reject { |l| l.empty? }
      return if clean.empty?
      push_history("#{nick}: #{clean.join(' ')}")
      mode = Coop::Config.get("sync_dialogues")
      return if mode == "0"
      if mode == "2" && SceneManager.scene_is?(Scene_Map) && $game_message && !$game_message.busy? &&
         !$game_message.visible && !($game_map && $game_map.interpreter.running?)
        without_send do
          $game_message.face_name = face_name.to_s
          $game_message.face_index = face_index.to_i
          clean[0, 4].each { |ln| $game_message.add(ln) }
        end
        return
      end
      @current = {
        "nick" => nick.to_s,
        "face_name" => face_name.to_s,
        "face_index" => face_index.to_i,
        "lines" => clean[0, 4],
        "until" => Time.now + 6.5
      }
      @dirty = true
    end

    def self.ensure_sprite
      if @sprite.nil? || @sprite.disposed?
        @vp ||= Viewport.new(0, 0, Graphics.width, Graphics.height)
        @vp.z = 9998
        @sprite = Sprite.new(@vp)
        @sprite.bitmap = Bitmap.new(624, 108)
        @sprite.x = 8
        @sprite.y = Graphics.height - 114
      end
    end

    def self.update
      return unless Coop::Net.active? && Coop::State.in_world?
      if @current && Time.now >= @current["until"]
        @current = nil
        @dirty = true
      end
      unless @current && (SceneManager.scene_is?(Scene_Map) || SceneManager.scene_is?(Scene_Battle))
        @sprite.visible = false if @sprite && !@sprite.disposed?
        return
      end
      ensure_sprite
      @sprite.visible = true
      # Если у локального игрока открыто своё окно диалога, переносим субтитры наверх
      want_y = ($game_message && $game_message.visible) ? 8 : (Graphics.height - 114)
      @sprite.y = want_y if @last_pos_y != want_y
      @last_pos_y = want_y

      return unless @dirty
      @dirty = false
      bmp = @sprite.bitmap
      bmp.clear
      bmp.fill_rect(0, 0, 624, 108, Color.new(10, 10, 18, 215))
      bmp.fill_rect(0, 0, 624, 2, Color.new(130, 165, 215, 220))
      bmp.fill_rect(0, 106, 624, 2, Color.new(130, 165, 215, 220))

      tx = 12
      fn = @current["face_name"].to_s
      unless fn.empty?
        begin
          fbmp = Cache.face(fn)
          fi = @current["face_index"].to_i
          rect = Rect.new((fi % 4) * 96, (fi / 4) * 96, 96, 96)
          bmp.blt(8, 6, fbmp, rect)
          tx = 114
        rescue Exception
        end
      end

      bmp.font.size = 14
      bmp.font.color = Color.new(140, 220, 255)
      bmp.draw_text(tx, 4, 614 - tx, 20, "[Диалог — #{@current['nick']}]")

      bmp.font.size = 16
      bmp.font.color = Color.new(245, 245, 245)
      @current["lines"].each_with_index do |line, i|
        bmp.draw_text(tx, 24 + i * 20, 614 - tx, 22, line)
      end
    rescue Exception => e
      Coop.log("Dialogue HUD error: #{e.message}")
    end

    def self.register_handlers
      Coop::Net.on("DLG_MSG") do |msg|
        show_subtitle(msg["nick"], msg["face_name"], msg["face_index"], msg["lines"])
      end

      Coop::Net.on("DLG_CHOICE") do |msg|
        txt = msg["text"].to_s
        next if txt.empty?
        nick = msg["nick"].to_s
        push_history("#{nick} выбрал: [#{txt}]")
        Coop::HUD.toast("#{nick} выбрал: #{txt}") if defined?(Coop::HUD)
      end
    end
  end
end

Coop::Dialogues.register_handlers

class Window_Message < Window_Base
  alias coop_dlg_process_all_text process_all_text
  def process_all_text
    if Coop::Net.connected? && Coop::State.in_world? && !Coop::Dialogues.suppress_send?
      lines = $game_message.texts.collect { |l| Coop::Dialogues.clean_line(l) }.reject { |l| l.empty? }
      if lines.any?
        Coop::Net.send_msg("DLG_MSG", {
          "nick" => Coop::Config.nick,
          "face_name" => $game_message.face_name.to_s,
          "face_index" => $game_message.face_index.to_i,
          "lines" => lines
        })
        Coop::Dialogues.push_history("Вы: #{lines.join(' ')}")
      end
    end
    coop_dlg_process_all_text
  end
end

class Window_ChoiceList < Window_Command
  alias coop_dlg_call_ok call_ok_handler
  def call_ok_handler
    if Coop::Net.connected? && Coop::State.in_world? && !Coop::Dialogues.suppress_send?
      ch = $game_message.choices[index]
      if ch
        clean = Coop::Dialogues.clean_line(ch)
        Coop::Net.send_msg("DLG_CHOICE", { "nick" => Coop::Config.nick, "text" => clean })
        Coop::Dialogues.push_history("Вы выбрали: [#{clean}]")
      end
    end
    coop_dlg_call_ok
  end
end

#==============================================================================
# ■ Окно истории диалогов (доступно через F8)
#==============================================================================
class Window_CoopDlgHistory < Window_Selectable
  def initialize
    @data = Coop::Dialogues.history.reverse
    super(0, 48, Graphics.width, Graphics.height - 48)
    create_contents
    draw_all_items
    select(0)
    activate
  end
  def item_max; [(@data ? @data.size : 0), 1].max; end
  def draw_item(index)
    txt = @data[index]
    return unless txt
    rect = item_rect_for_text(index)
    contents.font.size = 15
    draw_text(rect, txt)
  end
end

class Scene_CoopDlgHistory < Scene_MenuBase
  def start
    super
    @hdr = Window_Base.new(0, 0, Graphics.width, 48)
    @hdr.contents.draw_text(0, 0, Graphics.width - 24, 24, "История диалогов (Esc — назад)")
    @list = Window_CoopDlgHistory.new
    @list.set_handler(:cancel, method(:return_scene))
  end
end
