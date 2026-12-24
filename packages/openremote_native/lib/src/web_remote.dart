// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:ui_web' as ui_web;

import 'package:flutter/services.dart';
import 'package:web/web.dart' as web;

@JS('window.RTCPeerConnection')
external JSFunction? get _peerConstructor;

MethodChannel remoteChannel() => _WebChannel();

typedef _Message = Map<String, dynamic>;

Map<String, Object?> webJoinMessage(Map<String, Object?> args) => {
  'kind': 'join',
  // Chrome can receive RTP without assembling a frame at Retina sizes such
  // as 3840x2486. Let the host scale to the existing 3840x2400 UHD limit.
  'profile': args['profile'] == 'high' ? 'uhd' : args['profile'],
  for (final key in const [
    'token',
    'source',
    'target',
    'assistTarget',
    'verifyCode',
    'useFavoriteCode',
    'saveFavoriteCode',
    'mode',
    'relayOnly',
  ])
    if (args.containsKey(key)) key: args[key],
};

class _WebChannel extends MethodChannel {
  _WebChannel() : super('openremote_native/remote') {
    ui_web.platformViewRegistry.registerViewFactory(
      'openremote_native/web-video',
      (int viewId, {Object? params}) =>
          _sessions[params]?.video ?? web.HTMLDivElement(),
    );
  }

  final _sessions = <String, _Viewer>{};
  int _next = 0;
  Future<dynamic> Function(MethodCall)? _handler;

  @override
  void setMethodCallHandler(Future<dynamic> Function(MethodCall)? handler) {
    _handler = handler;
  }

  @override
  Future<T?> invokeMethod<T>(String method, [dynamic arguments]) async {
    if (method == 'available') {
      return {'helper': _peerConstructor != null, 'host': false} as T;
    }
    if (arguments is! _Message) throw MissingPluginException(method);
    final args = arguments;
    if (method == 'viewerStart') {
      if (_peerConstructor == null) throw MissingPluginException(method);
      final id = 'web-${++_next}';
      final viewer = _Viewer((event) {
        if (event['kind'] == 'ended') _sessions.remove(id);
        unawaited(
          _handler?.call(MethodCall('viewerEvent', {'id': id, 'event': event})),
        );
      });
      _sessions[id] = viewer;
      // Let ORRemoteViewer install its event stream before reporting failures.
      Timer.run(() => viewer.connect(args));
      return {'id': id, 'textureId': -1} as T;
    }
    final viewer = _sessions[args['id']];
    switch (method) {
      case 'viewerStop':
        viewer?.stop();
      case 'viewerInput':
        viewer?.input(args['input'] as _Message);
      case 'viewerMute':
        viewer?.mute(args['muted'] as bool);
      case 'viewerSmooth':
        // The browser owns the playback queue.
        break;
      default:
        throw MissingPluginException(method);
    }
    return null;
  }
}

class _Viewer {
  _Viewer(this.emit);

  final void Function(_Message) emit;
  final video = web.HTMLVideoElement()
    ..playsInline = true
    ..muted = true
    ..style.width = '100%'
    ..style.height = '100%'
    ..style.pointerEvents = 'none';
  final _audio = web.HTMLAudioElement();
  web.WebSocket? _socket;
  web.RTCPeerConnection? _peer;
  web.RTCDataChannel? _input, _motion;
  Timer? _deadline;
  bool _closed = false;
  bool _control = false;
  bool _hasFrame = false;
  bool _answering = false;

  void _timeout(int seconds, String message) {
    _deadline?.cancel();
    _deadline = Timer(Duration(seconds: seconds), () => stop(message));
  }

  void connect(_Message args) {
    if (_closed) return;
    try {
      final origin = Uri.parse(args['server'] as String);
      if (origin.origin != Uri.base.origin) {
        stop('请从远控服务器的网页发起连接');
        return;
      }
      final url = Uri(
        scheme: origin.scheme == 'https' ? 'wss' : 'ws',
        host: origin.host,
        port: origin.hasPort ? origin.port : null,
        path: '/api/controller',
      );
      final socket = _socket = web.WebSocket(url.toString());
      _timeout(15, '连接信令服务器超时');
      socket.onopen = ((web.Event _) {
        if (_closed) return;
        socket.send(jsonEncode(webJoinMessage(args)).toJS);
      }).toJS;
      socket.onmessage = ((web.MessageEvent event) {
        if (_closed) return;
        try {
          final msg = jsonDecode((event.data as JSString).toDart) as _Message;
          switch (msg['kind']) {
            case 'waiting':
              _timeout(50, '等待被控端确认超时');
              emit({'kind': 'state', 'state': 'waiting'});
            case 'accepted':
              if (_peer != null ||
                  (msg['mode'] != 'view' &&
                      !(msg['mode'] == 'control' &&
                          args['mode'] == 'control')) ||
                  (args['relayOnly'] == true && msg['relayOnly'] != true)) {
                stop('远控授权与请求不匹配');
                return;
              }
              _accept(msg);
            case 'offer':
              if (_peer == null || _answering) {
                stop('收到意外的远控协商请求');
                return;
              }
              _answering = true;
              unawaited(_answer(_peer!, msg['sdp'] as String));
            case 'error':
              stop(
                msg['error'] as String? ?? '连接失败',
                msg['errorCode'] as String?,
              );
            case 'end':
              stop(
                msg['error'] as String? ??
                    switch (msg['errorCode']) {
                      'host_closed' => '对方已结束远程控制',
                      'host_failed' => '被控端出错，连接已断开',
                      'host_disconnected' =>
                        '被控端已断开，可能是关机、断网或退出了 OpenRemote',
                      'taken_over' => '已有另一台设备接管控制',
                      'admin_ended' => '管理员已结束这次连接',
                      'session_limit' => '已达到单次连接的最长时间',
                      'auth_invalidated' => '账号登录已失效',
                      _ => _hasFrame ? null : '远端已结束连接',
                    },
                msg['errorCode'] as String?,
              );
          }
        } catch (_) {
          stop('无法处理远控信令');
        }
      }).toJS;
      socket.onerror = ((web.Event _) => stop('无法连接信令服务器')).toJS;
      socket.onclose = ((web.Event _) => stop('信令连接已断开')).toJS;
    } catch (_) {
      stop('无法建立信令连接');
    }
  }

  void _accept(_Message msg) {
    _control = msg['mode'] == 'control';
    final peer = _peer = web.RTCPeerConnection(
      web.RTCConfiguration(
        iceServers:
            (msg['iceServers'] as List? ?? const []).jsify()
                as JSArray<web.RTCIceServer>,
        iceTransportPolicy: msg['relayOnly'] == true ? 'relay' : 'all',
      ),
    );
    _timeout(30, '等待远端视频协商超时');
    emit({
      'kind': 'accepted',
      'mode': msg['mode'],
      'audio': msg['audio'] == true,
    });
    peer.onconnectionstatechange = ((web.Event _) {
      if (_closed) return;
      switch (peer.connectionState) {
        case 'connected':
          if (_hasFrame) _deadline?.cancel();
          emit({'kind': 'state', 'state': 'connected'});
        case 'disconnected':
          if (_hasFrame) _timeout(10, 'WebRTC 连接已中断');
        case 'failed':
        case 'closed':
          stop('WebRTC 连接失败');
      }
    }).toJS;
    peer.ondatachannel = ((web.RTCDataChannelEvent event) {
      if (!_control || _closed) return;
      final channel = event.channel;
      switch (channel.label) {
        case 'input-v1':
          _input = channel;
        case 'motion-v1':
          _motion = channel;
      }
    }).toJS;
    peer.ontrack = ((web.RTCTrackEvent event) {
      if (_closed) return;
      final track = event.track;
      if (track.kind == 'audio' && msg['audio'] == true) {
        _audio.srcObject = web.MediaStream()..addTrack(track);
        if (!_audio.muted) mute(false);
      }
      // The first video track is the H.264 desktop. Other senders may be
      // idle codec alternatives, secondary displays or application windows.
      if (track.kind != 'video' || video.srcObject != null) return;
      video.onloadeddata = _size.toJS;
      video.onresize = _size.toJS;
      video.onerror = ((web.Event _) => stop('浏览器无法解码远端画面')).toJS;
      track.onended = ((web.Event _) => stop()).toJS;
      video.srcObject = web.MediaStream()..addTrack(track);
      unawaited(
        video.play().toDart.then<void>(
          (_) {},
          onError: (Object _) => stop('浏览器无法播放远端画面'),
        ),
      );
    }).toJS;
  }

  Future<void> _answer(web.RTCPeerConnection peer, String sdp) async {
    try {
      await peer
          .setRemoteDescription(
            web.RTCSessionDescriptionInit(type: 'offer', sdp: sdp),
          )
          .toDart;
      if (_closed) return;
      // The broker forwards one answer when trickle ICE is not negotiated.
      final gathered = Completer<void>();
      peer.onicegatheringstatechange = ((web.Event _) {
        if (peer.iceGatheringState == 'complete' && !gathered.isCompleted) {
          gathered.complete();
        }
      }).toJS;
      await peer.setLocalDescription().toDart;
      if (_closed) return;
      if (peer.iceGatheringState != 'complete') {
        await gathered.future.timeout(
          const Duration(seconds: 8),
          onTimeout: () {},
        );
      }
      if (_closed) return;
      final answer = peer.localDescription!.sdp;
      if (!answer.contains('a=candidate:')) {
        stop('未找到可用的 WebRTC 网络路径');
        return;
      }
      _socket!.send(jsonEncode({'kind': 'answer', 'sdp': answer}).toJS);
      if (!_hasFrame) _timeout(25, '等待远端画面超时');
    } catch (_) {
      stop('WebRTC 视频协商失败');
    }
  }

  void _size(web.Event _) {
    if (_closed ||
        video.readyState < 2 ||
        video.videoWidth == 0 ||
        video.videoHeight == 0) {
      return;
    }
    _hasFrame = true;
    _deadline?.cancel();
    emit({
      'kind': 'video-size',
      'width': video.videoWidth,
      'height': video.videoHeight,
    });
  }

  void mute(bool muted) {
    _audio.muted = muted;
    if (!muted && _audio.srcObject != null) _audio.play().toDart.ignore();
  }

  void input(_Message data) {
    if (!_control || _closed) return;
    final motion = data['kind'] == 'move' || data['kind'] == 'move-relative';
    final channel = motion ? _motion : _input;
    if (channel == null || channel.readyState != 'open') return;
    if (motion && channel.bufferedAmount >= 16000) return;
    try {
      channel.send(jsonEncode(data).toJS);
    } catch (_) {
      stop('远控输入通道已中断');
    }
  }

  void stop([String? error, String? code]) {
    if (_closed) return;
    _closed = true;
    _deadline?.cancel();
    _socket?.close();
    _peer?.close();
    video.srcObject = null;
    _audio.srcObject = null;
    if (error != null) {
      emit({'kind': 'error', 'error': error, 'errorCode': ?code});
    }
    emit({'kind': 'ended'});
  }
}
