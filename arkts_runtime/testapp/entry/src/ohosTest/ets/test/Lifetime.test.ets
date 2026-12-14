import { describe, it, expect } from '@ohos/hypium';
import { runArkTSTest } from 'libohos_app_cangjie_entry.so';
import { Target } from './fixtures';

export default function lifetimeTest() {
  describe('Lifetime', () => {
    it('newScope', 0, () => {
      expect(runArkTSTest('lifetime.newScope', new Target())).assertEqual('');
    });
    it('repeatedRead', 0, () => {
      expect(runArkTSTest('lifetime.repeatedRead', new Target())).assertEqual('');
    });
    it('textCopies', 0, () => {
      expect(runArkTSTest('lifetime.textCopies', new Target())).assertEqual('');
    });
    it('optionImmediates', 0, () => {
      expect(runArkTSTest('lifetime.optionImmediates', new Target())).assertEqual('');
    });
    it('userInterfaceOnScalar', 0, () => {
      expect(runArkTSTest('lifetime.userInterfaceOnScalar', new Target())).assertEqual('');
    });
  });
}
