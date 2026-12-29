"""Owner-only adapter tests. The entire transport is synthetic; no device or credentials."""
import json
from pathlib import Path
import sys
import unittest
from types import SimpleNamespace
from unittest.mock import Mock
from urllib.parse import urlsplit, parse_qs

root=Path(__file__).resolve().parents[1]
sys.path[:0]=[str(root/'Runtime'),str(root/'Collector/.vendor')]
wire=Mock()
sys.modules['phone_http']=SimpleNamespace(request=wire)
import owner_control as control
import phone_client as readings

CAR="TESTVEH1CLE000001"
BASE=dict(vin=CAR,session=dict(device_id='A'*32,jwt_token='fake',access_token='test-only',refresh_token='unused'))
def envelope(data,code="000000"):
    return 200,json.dumps(dict(code=code,data=data,msg='never-display')).encode()
def run(mode='send',value='lock',**extra):
    req={**BASE,mode:value,**extra}
    response=control.call(json.dumps(req))
    assert not any(field in response for field in (CAR,'never-display','test-only','unused','jwt_token'))
    return json.loads(response)
class TestDirect(unittest.TestCase):
    def setUp(self):
        wire.reset_mock(side_effect=True)
        wire.return_value=envelope({'sessionId':'test-01'})
    def test_only_owner_channel(self):
        for op in ['send','ticket','control','write','command']:
            req=dict(BASE,op=op,send='lock')
            self.assertEqual(json.loads(readings.call(json.dumps(req))),{'status':'invalid'})
        self.assertEqual(set(readings._ALLOWED),{'login','sms','read'})
        self.assertFalse(wire.called)
    def test_reject_bad_inputs(self):
        for v in ['windows','flash','unlock_driver','raw','sentinel','',None,False,{},1,['lock']]:
            self.assertEqual(run(value=v),{'status':'invalid'})
        for invalid in [dict(vin=''),dict(session={}),dict(url='other'),dict(ticket='x'),dict(payload={}),dict(auto_refresh=True)]:
            self.assertEqual(run(**invalid),{'status':'invalid'})
        for v in [10,'','../a','%0d','foo?other=2','a&b','a b','x'*257]:
            self.assertEqual(run('ticket',v),{'status':'invalid'})
        self.assertEqual(json.loads(control.call('{"send":"airOn","send":"unlock"}')),{'status':'invalid'})
        self.assertFalse(wire.called)
    def test_fixed_templates(self):
        expected={'airOn':('ZAF','',{'AC':True,'AC.temp':'22.0','AC.duration':15}),
                  'airOff':('ZAF','',{'AC':False}),'lock':('RDL','stop',{'door':'all'}),
                  'unlock':('RDU','start',{'door':'all'}),'horn':('RHL','',{'rhl':'horn-light-flash'}),
                  'sentryOn':('RSM','start',{'rsm':'6'}),'sentryOff':('RSM','stop',{'rsm':'6'})}
        for action,(service,cmd,params) in expected.items():
            wire.reset_mock()
            fields=dict(halfDegrees=44,minutes=15) if action=='airOn' else {}
            self.assertEqual(run(value=action,**fields),{'status':'accepted','ticket':'test-01'})
            self.assertEqual(wire.call_count,1)
            method,url,_,body=wire.call_args.args
            self.assertEqual(method,'POST')
            self.assertEqual(urlsplit(url).hostname,readings._TSP)
            self.assertEqual(urlsplit(url).path,readings.api.const.PATH_LEGACY_CONTROL)
            self.assertNotIn(CAR,url)
            self.assertEqual(json.loads(body),dict(serviceId=service,command=cmd,
                 setting=dict(serviceParameters=[dict(key=k,value=v) for k,v in params.items()])))
    def test_sentry_has_no_generic_write_or_implicit_retry(self):
        for action in ("sentryOn","sentryOff"):
            for extra in [dict(rsm="0"),dict(command="toggle"),dict(minutes=15),dict(ticket="token")]:
                self.assertEqual(run(value=action,**extra),{"status":"invalid"})
            self.assertEqual(json.loads(readings.call(json.dumps(dict(BASE,op=action))))["status"],"invalid")
        self.assertFalse(wire.called)
        for action in ("sentryOn","sentryOff"):
            for response in [OSError(),(403,b""),(429,b""),envelope({}),envelope({"vin":"TESTVEH1CLE000002","sessionId":"x"})]:
                wire.reset_mock()
                wire.side_effect=[response]
                self.assertNotIn(run(value=action)["status"],("accepted","done"))
                self.assertEqual(wire.call_count,1)

    def test_sentry_does_not_infer_from_locks_or_usage_mode(self):
        import time
        for flag in [0,1,2,"0","1","2",3,4,None,False,True,"enabled","off"]:
            basic={"speed":0,"usageMode":1}
            if flag is not None:
                basic["vstdModeStatus"]=flag
            data={"basic":basic,"updateTime":int(time.time()*1000)-2000,
                  "electricVehicleStatus":{"chargeLevel":70},"drivingSafetyStatus":{"centralLockingStatus":2}}
            row=readings._reading(data,CAR)
            value=row.get("signals",{}).get("vstdModeStatus")
            expected=int(flag) if type(flag) in (str,int) and str(flag).isdigit() else None
            self.assertEqual(value,expected)
            self.assertNotIn("usageMode",row)
        self.assertFalse(wire.called)

    def test_climate_bounds(self):
        for extra in [{},{'minutes':5},{'halfDegrees':48},{'halfDegrees':48,'minutes':5,'other':5},
                      {'halfDegrees':48,'minutes':5,'ticket':'never'}]:
            self.assertEqual(run(value='airOn',**extra),{'status':'invalid'})
        for bad in [True,False,None,'48',-2,0,31,57,48.0,[],{}]:
            self.assertEqual(run(value='airOn',halfDegrees=bad,minutes=5),{'status':'invalid'})
        for bad in [True,None,'15',0,-1,7,16,60,15.0,[],{}]:
            self.assertEqual(run(value='airOn',halfDegrees=48,minutes=bad),{'status':'invalid'})
        for mode,command in [('send','airOff'),('send','lock'),('send','unlock'),('send','horn'),('ticket','test-01')]:
            self.assertEqual(run(mode,command,halfDegrees=48,minutes=5),{'status':'invalid'})
        self.assertFalse(wire.called)
        for half in range(32,57):
            for minutes in [5,10,15,20,30]:
                wire.reset_mock()
                self.assertEqual(run(value='airOn',halfDegrees=half,minutes=minutes)['status'],'accepted')
                self.assertEqual(wire.call_count,1)
                payload=json.loads(wire.call_args.args[3])
                self.assertEqual(payload['setting']['serviceParameters'],[
                    dict(key='AC',value=True),dict(key='AC.temp',value=f'{half/2:.1f}'),
                    dict(key='AC.duration',value=minutes)])
    def test_one_post_no_refresh(self):
        for response in [(401,b''),(403,b''),envelope({},readings.api.const.NET_CODE_TOKEN_EXPIRE),
                         OSError(),(502,b'bad'),(200,b'not json'),(200,b'{"data":1,"data":2}'),
                         envelope({},code='reject'),envelope({'sessionId':'bad value'}),
                         envelope({'sessionId':'abc','vin':'TESTVEH1CLE000002'})]:
            wire.reset_mock()
            wire.side_effect=[response]
            self.assertNotIn(run()['status'],['accepted','done'])
            self.assertEqual(wire.call_count,1)
    def test_result_not_inferred(self):
        for code,expected in [('1','done'),(1,'done'),('2','rejected'),(2,'rejected'),
                              (0,'pending'),('0','pending'),(None,'pending'),(True,'unknown'),('OK','unknown')]:
            wire.reset_mock()
            wire.side_effect=[envelope({'status':code})]
            self.assertEqual(run('ticket','t-1'),{'status':expected})
            method,url,_,body=wire.call_args.args
            self.assertEqual(wire.call_count,1)
            self.assertEqual((method,body),('GET',None))
            self.assertEqual(parse_qs(urlsplit(url).query),{'sessionId':['t-1']})
        for data in [{'status':'1','sessionId':'other'},{'status':'1','vin':'TESTVEH1CLE000002'}]:
            wire.side_effect=[envelope(data)]
            self.assertEqual(run('ticket','t-1'),{'status':'unknown'})
        wire.side_effect=[envelope({'status':'1'},code='DENIED')]
        self.assertEqual(run('ticket','t-1'),{'status':'denied'})
    def test_remote_climate_signal(self):
        for flag,expected in [(True,True),('true',True),(False,False),('False',False),('1',None),(1,None),('yes',None),(None,None)]:
            wire.reset_mock()
            wire.side_effect=[envelope({'updateTime':1_700_000_000_000,'vin':CAR,
                'electricVehicleStatus':{'chargeLevel':76},
                'climateStatus':{'preClimateActive':flag,'activeStatus':1,'interiorTemp':30.5}})]
            out=json.loads(readings.call(json.dumps(dict(BASE,op='read'))))
            self.assertIs(out['reading'].get('remoteClimate'),expected)
            self.assertEqual(wire.call_count,1)
            self.assertEqual(wire.call_args.args[0],'GET')
    def test_no_ambiguous_approval(self):
        for blob in [b'{"code":"000000","data":{"status":true}}',
                     b'{"code":"000000","data":{"status":"1","status":"2"}}',
                     b'{"code":"000000","data":{"status":"1","vin":"OTHER"}}',
                     b'{"data":{"status":1}}',b'{}']:
            wire.side_effect=[(200,blob)]
            self.assertNotEqual(run('ticket','t-1')['status'],'done')
    def test_limit(self):
        for status,expected in [(429,'limited'),(503,'temporary')]:
            wire.reset_mock()
            wire.side_effect=[(status,b'', '1800')]
            self.assertEqual(run(),{'status':expected,'retryAfter':1800})
            self.assertEqual(wire.call_count,1)
if __name__=='__main__':unittest.main()
