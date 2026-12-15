import { useEffect, useState } from 'react';
import { AccessibilityInfo } from 'react-native';

// Subscribe once per catalog, never per visible product.
export function useReducedMotion() {
  const [reduced, setReduced] = useState(true);
  useEffect(() => {
    let current = true;
    const subscription = AccessibilityInfo.addEventListener('reduceMotionChanged', value => {
      current = false;
      setReduced(value);
    });
    void AccessibilityInfo.isReduceMotionEnabled().then(value => { if (current) setReduced(value); }, () => {});
    return () => { current = false; subscription.remove(); };
  }, []);
  return reduced;
}
