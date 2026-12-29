"""Seven foreground-only owner actions. No queue, raw action, token refresh or resend.

Control builders and result semantics adapted from DmytroVA/zeekr-ha-integration
2f24d0acca96, controls.py and commands.py. MIT, see bundled license.
The background/shortcut reader continues to use phone_client.call exclusively.
"""
import asyncio
import json
import re

from phone_client import _HTTP, _Failure, _TSP, _VIN, _unique_fields, api

_SEND = api.const.PATH_LEGACY_CONTROL
_RESULT = "/ms-remote-control/v1.0/remoteControl/queryProcessResult"
_TICKET = re.compile(r"[a-zA-Z0-9._:-]{1,160}")
_COMMANDS = {
    "airOff": ("ZAF", "", {"AC": False}),
    "lock": ("RDL", "stop", {"door": "all"}),
    "unlock": ("RDU", "start", {"door": "all"}),
    "horn": ("RHL", "", {"rhl": "horn-light-flash"}),
    "sentryOn": ("RSM", "start", {"rsm": "6"}),
    "sentryOff": ("RSM", "stop", {"rsm": "6"}),
}

class _OwnerHTTP(_HTTP):
    routes = {"send": {("POST", _TSP, _SEND)}, "ticket": {("GET", _TSP, _RESULT)}}


async def _run(obj):
    if not isinstance(obj, dict):
        raise _Failure("invalid")
    opening = obj.get("send") == "airOn"
    fields = {"vin", "session", "send"}
    if opening:
        fields.update(("halfDegrees", "minutes"))
    sending = set(obj) == fields
    if not sending and set(obj) != {"vin", "session", "ticket"}:
        raise _Failure("invalid")
    vin, session = obj["vin"], obj["session"]
    if not (isinstance(vin, str) and _VIN.fullmatch(vin) and isinstance(session, dict)):
        raise _Failure("invalid")
    device_id = session.get("device_id")
    tokens = {k: session.get(k) for k in ("access_token", "jwt_token", "refresh_token")}
    if not (isinstance(device_id, str) and re.fullmatch("[0-9A-F]{32}", device_id)
            and all(isinstance(v, str) and len(v) <= 16384 for v in tokens.values())
            and tokens["access_token"] and tokens["jwt_token"]):
        raise _Failure("invalid")
    account = api.Account(device=api.DeviceInfo(device_id=device_id, region_code="+86"),
                          tokens=api.Tokens(**tokens))
    client = api.LegacyZeekrClient(account, _OwnerHTTP("send" if sending else "ticket"))
    if sending:
        action = obj["send"]
        if opening:
            half, minutes = obj["halfDegrees"], obj["minutes"]
            if type(half) is not int or not 32 <= half <= 56 or type(minutes) is not int or minutes not in (5, 10, 15, 20, 30):
                raise _Failure("invalid")
            service, command = "ZAF", ""
            values = {"AC": True, "AC.temp": f"{half / 2:.1f}", "AC.duration": minutes}
        elif isinstance(action, str) and action in _COMMANDS:
            service, command, values = _COMMANDS[action]
        else:
            raise _Failure("invalid")
        params = [dict(key=k, value=v) for k, v in values.items()]
        body = dict(serviceId=service, command=command, setting=dict(serviceParameters=params))
        reply = await client.tsp_request("POST", _SEND, payload=body, vin=vin, auto_refresh=False)
    else:
        ticket = obj["ticket"]
        if not isinstance(ticket, str) or not _TICKET.fullmatch(ticket):
            raise _Failure("invalid")
        reply = await client.tsp_request("GET", _RESULT, params={"sessionId": ticket},
                                         vin=vin, auto_refresh=False)
    code = reply.get("code")
    if code in (api.const.NET_CODE_LIMIT, api.const.NET_CODE_FREQUENT):
        raise _Failure("limited")
    if code != api.const.NET_CODE_SUCCESS:
        raise _Failure("denied" if isinstance(code, (int, str)) and code else "unknown")
    data = reply.get("data")
    if not isinstance(data, dict) or any(row.get("vin", vin) != vin for row in (reply, data)):
        raise _Failure("unknown")
    sid = data.get("sessionId")
    if sending:
        if type(sid) not in (str, int) or not _TICKET.fullmatch(str(sid)):
            raise _Failure("unknown")
        return dict(status="accepted", ticket=str(sid))
    if sid is not None and str(sid) != ticket:
        raise _Failure("unknown")
    value = data.get("status")
    status = {"0": "pending", "1": "done", "2": "rejected"}.get(str(value), "unknown")
    return dict(status="pending" if value is None else status)


def call(payload):
    try:
        try:
            obj = json.loads(payload, object_pairs_hook=_unique_fields)
        except (ValueError, _Failure):
            raise _Failure("invalid") from None
        result = asyncio.run(_run(obj))
    except _Failure as exc:
        result = dict(status=exc.args[0])
        if len(exc.args) == 2 and exc.args[1]:
            result["retryAfter"] = exc.args[1]
    except api.errors.ZeekrAuthError:
        result = dict(status="denied")
    except Exception:
        result = dict(status="unknown")
    return json.dumps(result, separators=(",", ":"))
