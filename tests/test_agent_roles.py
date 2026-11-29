import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / '.agents/agents'


def entries(header, name):
    match = re.search(r'^' + re.escape(name) + r':\n((?:  - [^\n]+\n)+)', header, re.M)
    return re.findall(r'^  - (.+)$', match.group(1), re.M) if match else []


class AgentRoleTest(unittest.TestCase):
    def test_specialists_can_request_native_read_only_subtasks(self):
        paths = sorted(ROOT.glob('*.md'))
        self.assertGreaterEqual(len(paths), 13)
        for file in paths:
            if file.stem == 'layer-sort-lead':
                continue
            with self.subTest(role=file.stem):
                head = file.read_text().split('---', 2)[1]
                tools, children = entries(head, 'tools'), entries(head, 'agents')
                self.assertIn('invoke_subagent', tools)
                self.assertIn('manage_subagents', tools)
                self.assertTrue(children)
                for child in children:
                    self.assertTrue((ROOT / child).is_file(), child)
                    child_head = (ROOT / child).read_text().split('---', 2)[1]
                    self.assertNotIn('write_file', entries(child_head, 'tools'), child)
                    self.assertNotIn('edit_file', entries(child_head, 'tools'), child)

    def test_every_agent_declares_available_project_skills_and_inherits_model(self):
        for file in ROOT.glob('*.md'):
            with self.subTest(role=file.stem):
                head = file.read_text().split('---', 2)[1]
                self.assertRegex(head, r'(?m)^model: inherit$')
                skills = entries(head, 'skills')
                self.assertTrue(skills)
                for skill in skills:
                    self.assertTrue(skill.startswith('skills/'), skill)
                    self.assertTrue((ROOT.parent / skill / 'SKILL.md').is_file(), skill)

    def test_reviewer_remains_read_only_and_cannot_delegate_implementation(self):
        head = (ROOT / 'reviewer.md').read_text().split('---', 2)[1]
        self.assertNotIn('write_file', entries(head, 'tools'))
        self.assertNotIn('edit_file', entries(head, 'tools'))
        self.assertNotIn('implementer.md', entries(head, 'agents'))


if __name__ == '__main__':
    unittest.main()
