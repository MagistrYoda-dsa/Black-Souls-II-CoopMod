# encoding: utf-8
#==============================================================================
# ■ CoopMod/06_trade.rb — Двухфазный обмен (Трейд) предметами, оружием, бронёй и душами
#==============================================================================

module Coop
  module Trade
    @invite_pending = nil
    @active = false
    @my_items = {}    # { ["i"|"w"|"a", id] => qty }
    @my_gold = 0
    @my_rev = 0
    @my_lock = false
    @peer_items = {}
    @peer_gold = 0
    @peer_rev = 0
    @peer_lock = false
    @committed = false
    @cancelled = false
    @dirty_ui = true

    def self.invite_pending; @invite_pending; end
    def self.active?; @active; end
    def self.my_items; @my_items; end
    def self.my_gold; @my_gold; end
    def self.my_lock?; @my_lock; end
    def self.peer_items; @peer_items; end
    def self.peer_gold; @peer_gold; end
    def self.peer_lock?; @peer_lock; end
    def self.committed?; @committed; end
    def self.cancelled?; @cancelled; end
    def self.dirty_ui?; @dirty_ui; end
    def self.clear_dirty; @dirty_ui = false; end

    def self.reset
      @active = false
      @invite_pending = nil
      @my_items = {}
      @my_gold = 0
      @my_rev = 0
      @my_lock = false
      @peer_items = {}
      @peer_gold = 0
      @peer_rev = 0
      @peer_lock = false
      @committed = false
      @cancelled = false
      @dirty_ui = true
    end

    def self.tradable_item?(obj)
      return false if obj.nil?
      return false if obj.is_a?(RPG::Item) && Coop::State.sync_item?(obj)
      true
    end

    def self.item_key(obj)
      return ["w", obj.id] if obj.is_a?(RPG::Weapon)
      return ["a", obj.id] if obj.is_a?(RPG::Armor)
      ["i", obj.id]
    end

    def self.lookup_obj(kind, id)
      return $data_weapons[id.to_i] if kind == "w"
      return $data_armors[id.to_i] if kind == "a"
      $data_items[id.to_i]
    end

    def self.start_trade
      return unless Coop::Net.connected? && Coop::State.in_world?
      reset
      @active = true
      Coop::Net.send_msg("TRD_OPEN", { "nick" => Coop::Config.nick })
      SceneManager.call(Scene_CoopTrade)
    end

    def self.accept_invite
      return unless @invite_pending && Coop::Net.connected?
      return if SceneManager.scene_is?(Scene_Battle) || $game_message.busy?
      reset
      @active = true
      Coop::Net.send_msg("TRD_OPEN", { "nick" => Coop::Config.nick })
      SceneManager.call(Scene_CoopTrade)
    end

    def self.add_my_item(obj, delta = 1)
      return unless @active && tradable_item?(obj)
      k = item_key(obj)
      cur = @my_items[k] || 0
      owned = $game_party.item_number(obj)
      nxt = [[cur + delta, 0].max, owned].min
      return if nxt == cur
      if nxt == 0
        @my_items.delete(k)
      else
        @my_items[k] = nxt
      end
      bump_offer
    end

    def self.add_my_gold(delta)
      return unless @active
      nxt = [[@my_gold + delta, 0].max, $game_party.gold].min
      return if nxt == @my_gold
      @my_gold = nxt
      bump_offer
    end

    def self.clear_my_offer
      return unless @active
      @my_items.clear
      @my_gold = 0
      bump_offer
    end

    def self.bump_offer
      @my_rev += 1
      @my_lock = false
      @peer_lock = false
      @dirty_ui = true
      items_arr = @my_items.collect { |k, qty| [k[0], k[1], qty] }
      Coop::Net.send_msg("TRD_OFFER", { "rev" => @my_rev, "items" => items_arr, "gold" => @my_gold })
    end

    def self.toggle_lock
      return unless @active
      @my_lock = !@my_lock
      @dirty_ui = true
      Coop::Net.send_msg("TRD_LOCK", { "rev" => @my_rev, "lock" => @my_lock })
      try_host_commit
    end

    def self.try_host_commit
      return unless Coop::Net.host? && @active && @my_lock && @peer_lock && !@committed
      host_items = @my_items.collect { |k, qty| [k[0], k[1], qty] }
      cli_items = @peer_items.collect { |k, qty| [k[0], k[1], qty] }
      pkt = {
        "h_rev" => @my_rev,
        "c_rev" => @peer_rev,
        "h_items" => host_items,
        "h_gold" => @my_gold,
        "c_items" => cli_items,
        "c_gold" => @peer_gold
      }
      Coop::Net.send_msg("TRD_COMMIT", pkt)
      execute_commit(host_items, @my_gold, cli_items, @peer_gold)
    end

    def self.execute_commit(give_items, give_gold, recv_items, recv_gold)
      return if @committed
      # Валидация что все отдаваемые ресурсы всё ещё есть в наличии
      if $game_party.gold < give_gold.to_i
        cancel_trade("Недостаточно душ для обмена")
        return
      end
      give_items.each do |k, id, qty|
        obj = lookup_obj(k, id)
        if !obj || $game_party.item_number(obj) < qty.to_i
          cancel_trade("Предмет отсутствует в инвентаре")
          return
        end
      end
      Coop::State.without_broadcast do
        $game_party.lose_gold(give_gold.to_i) if give_gold.to_i > 0
        $game_party.gain_gold(recv_gold.to_i) if recv_gold.to_i > 0
        give_items.each do |k, id, qty|
          obj = lookup_obj(k, id)
          $game_party.lose_item(obj, qty.to_i) if obj
        end
        recv_items.each do |k, id, qty|
          obj = lookup_obj(k, id)
          $game_party.gain_item(obj, qty.to_i) if obj
        end
      end
      @committed = true
      @dirty_ui = true
      Sound.play_shop
      Coop::HUD.toast("Обмен успешно завершён!")
    end

    def self.cancel_trade(reason = "Обмен отменён")
      was = @active
      Coop::Net.send_msg("TRD_CANCEL", { "msg" => reason }) if was && Coop::Net.connected?
      @cancelled = true
      @active = false
      @invite_pending = nil
      @dirty_ui = true
      Coop::HUD.toast(reason) if was
    end

    def self.register_handlers
      Coop::Net.on("TRD_OPEN") do |msg|
        if @active
          # Напарник уже в окне трейда — сразу обновим своё предложение
          items_arr = @my_items.collect { |k, qty| [k[0], k[1], qty] }
          Coop::Net.send_msg("TRD_OFFER", { "rev" => @my_rev, "items" => items_arr, "gold" => @my_gold })
          @dirty_ui = true
        else
          @invite_pending = msg["nick"].to_s
          Coop::HUD.toast("#{msg['nick']} предлагает обмен! [F5] — открыть трейд") if defined?(Coop::HUD)
        end
      end

      Coop::Net.on("TRD_OFFER") do |msg|
        next unless @active
        @peer_items = {}
        (msg["items"] || []).each do |k, id, qty|
          @peer_items[[k.to_s, id.to_i]] = qty.to_i if qty.to_i > 0
        end
        @peer_gold = [msg["gold"].to_i, 0].max
        @peer_rev = msg["rev"].to_i
        @my_lock = false
        @peer_lock = false
        @dirty_ui = true
      end

      Coop::Net.on("TRD_LOCK") do |msg|
        next unless @active
        if msg["rev"].to_i == @peer_rev
          @peer_lock = (msg["lock"] == true)
          @dirty_ui = true
          try_host_commit
        end
      end

      Coop::Net.on("TRD_COMMIT") do |msg|
        next unless @active && Coop::Net.client?
        if msg["c_rev"].to_i == @my_rev && msg["h_rev"].to_i == @peer_rev && @my_lock
          execute_commit(msg["c_items"] || [], msg["c_gold"].to_i, msg["h_items"] || [], msg["h_gold"].to_i)
        else
          cancel_trade("Рассинхрон сделки, обмен отменён")
        end
      end

      Coop::Net.on("TRD_CANCEL") do |msg|
        @invite_pending = nil
        if @active
          @cancelled = true
          @active = false
          @dirty_ui = true
          Coop::HUD.toast(msg["msg"].to_s)
        end
      end
    end
  end
end

Coop::Trade.register_handlers

#==============================================================================
# ■ Окно и сцена обмена (Scene_CoopTrade)
#==============================================================================
class Window_TradeOffer < Window_Base
  def initialize
    super(0, 0, Graphics.width, 196)
    refresh
  end

  def refresh
    contents.clear
    mid = contents.width / 2
    contents.fill_rect(mid - 1, 0, 2, contents.height, Color.new(90, 120, 160, 180))

    draw_side(0, mid - 8, "Вы отдаёте", Coop::Trade.my_items, Coop::Trade.my_gold, Coop::Trade.my_lock?)
    p_name = Coop::State.remote_pos["name"].to_s
    p_name = "Напарник" if p_name.empty?
    draw_side(mid + 8, mid - 8, "#{p_name} отдаёт", Coop::Trade.peer_items, Coop::Trade.peer_gold, Coop::Trade.peer_lock?)
  end

  def draw_side(x, w, title, items, gold, locked)
    contents.font.size = 16
    change_color(locked ? text_color(3) : system_color)
    st = locked ? " [ГОТОВ]" : ""
    draw_text(x, 0, w, 24, "#{title}#{st}")
    change_color(normal_color)
    contents.font.size = 14
    draw_text(x, 24, w, 20, "Души: #{gold}")
    y = 46
    shown = 0
    items.each do |key, qty|
      break if shown >= 5
      obj = Coop::Trade.lookup_obj(key[0], key[1])
      next unless obj
      draw_icon(obj.icon_index, x, y)
      draw_text(x + 26, y, w - 70, 24, obj.name)
      draw_text(x + w - 42, y, 40, 24, "x#{qty}", 2)
      y += 24
      shown += 1
    end
    if items.size > 5
      change_color(system_color)
      draw_text(x, y, w, 20, "...и ещё #{items.size - 5} поз.")
    end
  end
end

class Window_TradeCmd < Window_Command
  def initialize
    super(0, 196)
  end
  def window_width; 220; end
  def window_height; Graphics.height - 196; end
  def make_command_list
    add_command("Предложить из сумки", :pick_item)
    add_command("+100 душ", :gold_p100)
    add_command("+1000 душ", :gold_p1000)
    add_command("+10000 душ", :gold_p10k)
    add_command("Сбросить мою ставку", :clear_offer)
    lbl = Coop::Trade.my_lock? ? "Снять готовность" : "Подтвердить обмен"
    add_command(lbl, :toggle_lock)
    add_command("Отмена", :cancel)
  end
end

class Window_TradeBag < Window_Selectable
  def initialize
    @data = []
    super(220, 196, Graphics.width - 220, Graphics.height - 196)
    refresh
    deactivate
  end

  def item_max; @data ? @data.size : 0; end
  def item; @data[@index]; end

  def refresh
    @data = $game_party.all_items.select { |it| Coop::Trade.tradable_item?(it) }
    create_contents
    draw_all_items
  end

  def draw_item(index)
    it = @data[index]
    return unless it
    rect = item_rect_for_text(index)
    draw_item_name(it, rect.x, rect.y, true, rect.width - 64)
    owned = $game_party.item_number(it)
    offered = Coop::Trade.my_items[Coop::Trade.item_key(it)] || 0
    txt = offered > 0 ? "#{offered}/#{owned}" : "x#{owned}"
    draw_text(rect.x, rect.y, rect.width, line_height, txt, 2)
  end

  def update
    super
    if active && item && Input.trigger?(:LEFT)
      cur = Coop::Trade.my_items[Coop::Trade.item_key(item)] || 0
      if cur > 0
        Sound.play_cancel
        Coop::Trade.add_my_item(item, -1)
      else
        Sound.play_buzzer
      end
    end
  end
end

class Scene_CoopTrade < Scene_MenuBase
  def start
    super
    @offer_win = Window_TradeOffer.new
    @cmd = Window_TradeCmd.new
    @bag = Window_TradeBag.new
    @cmd.set_handler(:pick_item, method(:on_pick_item))
    @cmd.set_handler(:gold_p100, proc { Coop::Trade.add_my_gold(100); @cmd.activate })
    @cmd.set_handler(:gold_p1000, proc { Coop::Trade.add_my_gold(1000); @cmd.activate })
    @cmd.set_handler(:gold_p10k, proc { Coop::Trade.add_my_gold(10000); @cmd.activate })
    @cmd.set_handler(:clear_offer, proc { Coop::Trade.clear_my_offer; @cmd.activate })
    @cmd.set_handler(:toggle_lock, proc { Coop::Trade.toggle_lock; @cmd.refresh; @cmd.activate })
    @cmd.set_handler(:cancel, method(:on_cancel))

    @bag.set_handler(:ok, method(:on_bag_ok))
    @bag.set_handler(:cancel, method(:on_bag_cancel))
    @cmd.activate
  end

  def update
    super
    if !Coop::Net.connected?
      Coop::Trade.cancel_trade("Соединение потеряно")
      return_scene
      return
    end
    if Coop::Trade.committed? || Coop::Trade.cancelled?
      Coop::Trade.reset
      return_scene
      return
    end
    if Coop::Trade.dirty_ui?
      Coop::Trade.clear_dirty
      @offer_win.refresh
      @bag.refresh
      @cmd.refresh
    end
  end

  def on_pick_item
    @cmd.deactivate
    @bag.refresh
    @bag.select(0)
    @bag.activate
  end

  def on_bag_ok
    it = @bag.item
    if it
      cur = Coop::Trade.my_items[Coop::Trade.item_key(it)] || 0
      if cur < $game_party.item_number(it)
        Coop::Trade.add_my_item(it, 1)
      else
        Sound.play_buzzer
      end
    end
    @bag.activate
  end

  def on_bag_cancel
    @bag.deactivate
    @cmd.activate
  end

  def on_cancel
    Coop::Trade.cancel_trade("Обмен отменён")
    Coop::Trade.reset
    return_scene
  end
end
