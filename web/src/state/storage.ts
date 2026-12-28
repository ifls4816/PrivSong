// Small things go in localStorage, which can still be written while the page is closing; the library
// and the queue, which can hold thousands of songs, in IndexedDB.

export function readLocal<T>(key: string, fallback: T): T {
  try {
    const text = localStorage.getItem(`privsong.${key}`)
    return text === null ? fallback : (JSON.parse(text) as T)
  } catch {
    return fallback
  }
}

export function writeLocal(key: string, value: unknown): void {
  try {
    if (value === null || value === undefined) localStorage.removeItem(`privsong.${key}`)
    else localStorage.setItem(`privsong.${key}`, JSON.stringify(value))
  } catch { /* A full or forbidden storage only means it won't be remembered. */ }
}

let database: Promise<IDBDatabase> | undefined

function open(): Promise<IDBDatabase> {
  database ??= new Promise((resolve, reject) => {
    const request = indexedDB.open('privsong', 1)
    request.onupgradeneeded = () => request.result.createObjectStore('values')
    request.onsuccess = () => resolve(request.result)
    request.onerror = () => reject(request.error)
  })
  return database
}

async function run<T>(mode: IDBTransactionMode, action: (values: IDBObjectStore) => IDBRequest<T>): Promise<T> {
  const transaction = (await open()).transaction('values', mode)
  const request = action(transaction.objectStore('values'))
  return new Promise((resolve, reject) => {
    transaction.oncomplete = () => resolve(request.result)
    transaction.onabort = () => reject(transaction.error)
  })
}

/** Undefined when there's nothing there, or no database to look in (some private windows). */
export async function readLarge<T>(key: string): Promise<T | undefined> {
  try {
    return await run('readonly', (values) => values.get(key) as IDBRequest<T | undefined>)
  } catch {
    return undefined
  }
}

/** Throws when it couldn't be done, as nobody would notice otherwise. */
export async function removeLarge(key: string): Promise<void> {
  await run('readwrite', (values) => values.delete(key))
}

export async function writeLarge(key: string, value: unknown): Promise<void> {
  try {
    await run('readwrite', (values) => values.put(value, key))
  } catch (error) {
    console.warn(`${key} not saved`, error)
  }
}
