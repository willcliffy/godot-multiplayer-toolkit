@icon("res://addons/GodotMultiplayerToolkit/icons/gmt_icon.svg")
extends PanelContainer
class_name GMTConnectionPanel
## Optional drop-in connection UI prefab for GMTNetwork (Host / Join / Disconnect).

signal player_name_changed(new_name: String)
signal connection_requested()

@export var network_path: NodePath
@export var show_host_button: bool = true
@export var show_transport_selector: bool = true

var _network: GMTNetwork

@onready var _name_input: LineEdit = %PlayerNameInput
@onready var _host_input: LineEdit = %HostInput
@onready var _port_input: LineEdit = %PortInput
@onready var _transport_select: OptionButton = %TransportSelect
@onready var _transport_row: Control = %TransportRow
@onready var _host_button: Button = %HostButton
@onready var _join_button: Button = %JoinButton
@onready var _disconnect_button: Button = %DisconnectButton
@onready var _status_label: Label = %StatusLabel


func _ready() -> void:
	if not network_path.is_empty():
		var target := get_node_or_null(network_path)
		if target is GMTNetwork:
			bind_network(target)

	_host_button.visible = show_host_button
	_transport_row.visible = show_transport_selector

	_transport_select.clear()
	_transport_select.add_item("WebSocket", GMTNetwork.Transport.WEBSOCKET)
	_transport_select.add_item("ENet (UDP)", GMTNetwork.Transport.ENET)
	if OS.has_feature("web"):
		_transport_select.set_item_disabled(1, true)
		_transport_select.select(0)

	_name_input.text_changed.connect(func(new_text: String) -> void: player_name_changed.emit(new_text))
	_host_button.pressed.connect(_on_host_pressed)
	_join_button.pressed.connect(_on_join_pressed)
	_disconnect_button.pressed.connect(_on_disconnect_pressed)
	_refresh_ui()


## Binds this UI panel to a GMTNetwork node dynamically.
func bind_network(network: GMTNetwork) -> void:
	if _network == network:
		return
	_unbind_network()
	_network = network
	if _network == null:
		return

	_network.state_changed.connect(_on_network_state_changed)
	_network.connection_failed.connect(_on_connection_failed)
	_network.disconnected_from_server.connect(_on_disconnected_from_server)

	if _host_input != null:
		_host_input.text = _network.default_host
		_port_input.text = str(_network.default_port)
		_transport_select.select(0 if _network.transport == GMTNetwork.Transport.WEBSOCKET else 1)
	_refresh_ui()


func get_player_name() -> String:
	return _name_input.text.strip_edges() if _name_input != null else ""


func set_status(text: String) -> void:
	if _status_label != null:
		_status_label.text = text


func _unbind_network() -> void:
	if _network == null:
		return
	if _network.state_changed.is_connected(_on_network_state_changed):
		_network.state_changed.disconnect(_on_network_state_changed)
	if _network.connection_failed.is_connected(_on_connection_failed):
		_network.connection_failed.disconnect(_on_connection_failed)
	if _network.disconnected_from_server.is_connected(_on_disconnected_from_server):
		_network.disconnected_from_server.disconnect(_on_disconnected_from_server)
	_network = null


func _selected_transport() -> int:
	return _transport_select.get_selected_id()


func _parsed_port() -> int:
	var txt := _port_input.text.strip_edges()
	if txt.is_valid_int():
		return clampi(txt.to_int(), 1, 65535)
	return -1


func _on_host_pressed() -> void:
	if _network == null:
		return
	player_name_changed.emit(get_player_name())
	connection_requested.emit()
	_network.start_host(_parsed_port(), _selected_transport())


func _on_join_pressed() -> void:
	if _network == null:
		return
	player_name_changed.emit(get_player_name())
	connection_requested.emit()
	_network.start_client(_host_input.text.strip_edges(), _parsed_port(), _selected_transport())


func _on_disconnect_pressed() -> void:
	if _network != null:
		_network.shutdown()


func _on_network_state_changed(_new_state: GMTNetwork.ConnectionState) -> void:
	_refresh_ui()


func _on_connection_failed(_error: Error, reason: String) -> void:
	show()
	_refresh_ui()
	set_status("Failed: " + reason)


func _on_disconnected_from_server(reason: String) -> void:
	show()
	_refresh_ui()
	set_status(reason)


func _refresh_ui() -> void:
	if _network == null:
		_host_button.disabled = true
		_join_button.disabled = true
		_disconnect_button.visible = false
		_status_label.text = "No GMTNetwork bound."
		return

	var idle := _network.state == GMTNetwork.ConnectionState.DISCONNECTED
	_host_button.disabled = not idle
	_join_button.disabled = not idle
	_host_input.editable = idle
	_port_input.editable = idle
	_transport_select.disabled = not idle
	_disconnect_button.visible = not idle

	match _network.state:
		GMTNetwork.ConnectionState.DISCONNECTED:
			_status_label.text = "Ready to connect."
		GMTNetwork.ConnectionState.CONNECTING:
			_status_label.text = "Connecting to %s…" % _network.active_address
		GMTNetwork.ConnectionState.CONNECTED:
			_status_label.text = "Connected (Peer %d)" % _network.get_peer_id()
		GMTNetwork.ConnectionState.HOSTING:
			_status_label.text = "Hosting on port %d" % _network.active_port
