import hashlib
import io
import tempfile
import sys
import unittest
from contextlib import nullcontext
from pathlib import Path
from unittest.mock import patch

try:
    from PIL import Image
except ImportError:
    Image = None
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tools/device-tests'))
import session_play as play


@unittest.skipIf(Image is None, 'Pillow is unavailable')
class BatchTests(unittest.TestCase):
    xs = [200,350,500]
    ys = [930,850,770,690]
    colors = {None:(24,43,62), 0:(244,119,131), 1:(85,212,195)}
    before = [[0,1,1,1],[1,0,0],[0]]
    first = [[0,1,1,1],[1],[0,0,0]]
    second = [[0],[1,1,1,1],[0,0,0]]
    cap = {'runId':'1', 'commit':'a'*40, 'apkSha256':'b'*64}

    def png(self, board):
        image = Image.new('RGB',(720,1600))
        for x,tube in zip(self.xs,board):
            for i,y in enumerate(self.ys):
                color=self.colors[tube[i] if i < len(tube) else None]
                for dx in (-1,0,1):
                    for dy in (-1,0,1): image.putpixel((x+dx,y+dy),color)
        out=io.BytesIO(); image.save(out,format='PNG'); return out.getvalue()

    def run_batch(self, boards, move_response=None):
        state={'phase':'OPEN','inflight':False}
        move_response = move_response or {'status':'PASS','input_dispatched':True}
        with tempfile.TemporaryDirectory() as tmp:
            with (patch.object(play.device,'phone_lock',side_effect=lambda:nullcontext()),
                  patch.object(play,'read_state',return_value=state),
                  patch.object(play,'current_device',return_value='phone'),
                  patch.object(play,'grant',return_value=self.cap),
                  patch.object(play.device,'screen_size',return_value=(720,1600)),
                  patch.object(play.device,'focused_package',return_value=play.device.PACKAGE_ID),
                  patch.object(play.device,'adb_call',side_effect=[self.png(b) for b in boards]),
                  patch.object(play.device,'evidence_directory',return_value=Path(tmp)),
                  patch.object(play.device.visible_evidence,'publish',return_value={'status':'PASS'}),
                  patch.object(play,'move',return_value=move_response) as move,
                  patch.object(play,'write_state') as save):
                result=play.classic_batch(Path('/pin'),self.cap,'0111_100_0',
                                          '200_350_500','930_850_770_690','0','2')
            evidence = Path(tmp,'uncertain-checkpoint.png')
            content = evidence.read_bytes() if evidence.exists() else None
            return result,move.call_count,state,save.call_count,content

    def test_two_moves_run_with_checked_checkpoints(self):
        result,count,state,_,content=self.run_batch([self.before,self.first,self.second])
        self.assertEqual((result['status'],result['completed'],result['plan_complete']),('PASS',2,False))
        self.assertEqual(count,2)
        self.assertFalse(state['inflight'])
        self.assertNotIn('checkpoint_evidence',result)
        self.assertIsNone(content)

    def test_unexpected_checkpoint_blocks_future_inputs_and_saves_exact_image(self):
        result,count,state,saved,content=self.run_batch([self.before,self.before])
        self.assertEqual((result['status'],result['completed']),('UNKNOWN',0))
        self.assertEqual(count,1)
        self.assertEqual(state['phase'],'BLOCKED')
        self.assertTrue(state['inflight'])
        self.assertEqual(saved,1)
        self.assertEqual(content,self.png(self.before))
        self.assertEqual(result['checkpoint_evidence']['sha256'],hashlib.sha256(content).hexdigest())
        self.assertEqual(result['checkpoint_evidence']['visible_export']['status'],'PASS')

    def test_uncertain_dispatch_does_not_save_stale_pre_input_image(self):
        result,count,state,_,content=self.run_batch([self.before], {'status':'UNKNOWN'})
        self.assertEqual((result['status'],count,state['phase']),('UNKNOWN',1,'BLOCKED'))
        self.assertNotIn('checkpoint_evidence',result)
        self.assertIsNone(content)


if __name__ == '__main__':
    unittest.main()
