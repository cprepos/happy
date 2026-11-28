import { describe, expect, it } from 'vitest';

import { planApprovalMode } from './planApproval';

describe('planApprovalMode', () => {
  it('lands on auto when the approval names no mode', () => {
    expect(planApprovalMode(undefined)).toBe('auto');
  });

  it('keeps the mode the app sent, auto included', () => {
    expect(planApprovalMode('auto')).toBe('auto');
    expect(planApprovalMode('default')).toBe('default');
    expect(planApprovalMode('acceptEdits')).toBe('acceptEdits');
    expect(planApprovalMode('bypassPermissions')).toBe('bypassPermissions');
  });

  it('does not stay in plan mode after a plan is approved', () => {
    expect(planApprovalMode('plan')).toBe('auto');
  });
});
