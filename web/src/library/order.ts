/** Han characters sort by pinyin, as in the other clients; numbers by value, so 第2章 comes before 第10章. */
const collator = new Intl.Collator('zh-CN-u-co-pinyin', { sensitivity: 'base', numeric: true })

export const compareText = (a: string, b: string): number => collator.compare(a, b)
