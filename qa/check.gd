extends Node

func _ready():
	run.call_deferred()

func fail(reason):
	push_error(reason)
	get_tree().quit(9)

func run():
	var tree=get_tree()
	for i in 10: await tree.process_frame
	var title=tree.current_scene
	var updater=title.updates
	var session=get_node("/root/Session")
	var phase="initial" if updater.current=="0.1.8" else ("restart" if "--updated" in OS.get_cmdline_user_args() else "reopen")
	print("QA ",phase," ",OS.get_name()," ",updater.current," ",DisplayServer.get_name())
	if title.slot.is_empty() or session.prefs.keys.light_attack!=KEY_P:
		return fail("Missing hunter or binding")
	while updater.checking: await tree.process_frame
	if phase=="initial":
		if not title.showing_update or updater.available.get("version")!="0.1.9" or title.install.text!="Update now":
			return fail("Prompt failed: "+updater.status)
		print("QA selecting Update now ",updater.available.url)
		title.install.pressed.emit()
		return
	if updater.current!="0.1.9" or title.showing_update:
		return fail("Unexpected version or prompt")
	for button in title.box.get_children():
		if button is Button and button.text=="Load Game" and not button.disabled:
			print("QA selecting Load Game")
			button.pressed.emit()
			await tree.scene_changed
			await tree.create_timer(2.0).timeout
			var journal=get_node("/root/Journal")
			var gear=get_node("/root/Equipment")
			if not session.playing or not tree.current_scene.has_node("Player") or not tree.current_scene.get_node("Player").in_town:
				return fail("Did not reach village")
			if journal.rank!=3 or journal.fame!=45 or journal.active!="warg" or journal.progress!=1 or gear.item(0).name!="Zweihander of the Wolf" or gear.forge.supplies.get("Health Potion")!=7:
				return fail("Hunter changed")
			print("QA verified ",phase," village HR3 rep45 warg1 sword potions7 keyP")
			var f=FileAccess.open("user://"+phase+".ok",FileAccess.WRITE)
			f.store_string(updater_version())
			f.close()
			tree.root.propagate_notification(Node.NOTIFICATION_WM_CLOSE_REQUEST)
			if tree.auto_accept_quit: tree.quit()
			return
	fail("Load Game unavailable")

func updater_version():
	return ProjectSettings.get_setting("application/config/version")
