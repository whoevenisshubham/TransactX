import { useCallback, useEffect, useState } from "react";

export type Resource<T> = {
  key: string;
  data: T | null;
  loading: boolean;
  refreshing: boolean;
  stale: boolean;
  error: string | null;
  fetchedAt: string | null;
  revision: number;
};

export type ResourceLoader<T> = (signal: AbortSignal) => Promise<T>;

export type TrackedResourceState<T> = {
  load: ResourceLoader<T>;
  resource: Resource<T>;
};

export function createInitialResourceState<T>(
  key: string,
  load: ResourceLoader<T>,
  revision = 0,
): TrackedResourceState<T> {
  return {
    load,
    resource: {
      key,
      data: null,
      loading: true,
      refreshing: false,
      stale: false,
      error: null,
      fetchedAt: null,
      revision,
    },
  };
}

export function resetResourceState<T>(
  previous: TrackedResourceState<T>,
  key: string,
  revision: number,
  load: ResourceLoader<T>,
): TrackedResourceState<T> {
  const prior = previous.resource.key === key ? previous.resource.data : null;
  return {
    load,
    resource: {
      key,
      data: prior,
      loading: prior === null,
      refreshing: prior !== null,
      stale: prior !== null,
      error: null,
      fetchedAt: prior === null ? null : previous.resource.fetchedAt,
      revision,
    },
  };
}

export function applyResourceSuccess<T>(
  previous: TrackedResourceState<T>,
  request: { key: string; revision: number; load: ResourceLoader<T> },
  data: T,
  fetchedAt: string = new Date().toISOString(),
): TrackedResourceState<T> {
  if (
    previous.resource.key !== request.key ||
    previous.resource.revision !== request.revision ||
    previous.load !== request.load
  ) {
    return previous;
  }
  return {
    load: previous.load,
    resource: {
      key: request.key,
      data,
      loading: false,
      refreshing: false,
      stale: false,
      error: null,
      fetchedAt,
      revision: request.revision,
    },
  };
}

export function applyResourceFailure<T>(
  previous: TrackedResourceState<T>,
  request: { key: string; revision: number; load: ResourceLoader<T> },
  error: unknown,
): TrackedResourceState<T> {
  if (
    previous.resource.key !== request.key ||
    previous.resource.revision !== request.revision ||
    previous.load !== request.load
  ) {
    return previous;
  }
  return {
    load: previous.load,
    resource: {
      ...previous.resource,
      loading: false,
      refreshing: false,
      stale: previous.resource.data !== null,
      error: error instanceof Error ? error.message : "Could not load this resource.",
      revision: request.revision,
    },
  };
}

/** Keep old data visibly stale while an authoritative replacement is fetched. */
export function useResource<T>(key: string, load: ResourceLoader<T>) {
  const [revision, setRevision] = useState(0);
  const [tracked, setTracked] = useState<TrackedResourceState<T>>(() =>
    createInitialResourceState(key, load, 0),
  );
  const refresh = useCallback(() => setRevision((current) => current + 1), []);

  const [prevKey, setPrevKey] = useState(key);
  const [prevRev, setPrevRev] = useState(revision);
  const [prevLoad, setPrevLoad] = useState(() => load);
  if (key !== prevKey || revision !== prevRev || load !== prevLoad) {
    setPrevKey(key);
    setPrevRev(revision);
    setPrevLoad(() => load);
    setTracked(resetResourceState(tracked, key, revision, load));
  }

  useEffect(() => {
    const controller = new AbortController();
    const request = { key, revision, load };
    load(controller.signal)
      .then((data) => {
        if (!controller.signal.aborted) {
          setTracked((previous) => applyResourceSuccess(previous, request, data));
        }
      })
      .catch((error: unknown) => {
        if (!controller.signal.aborted) {
          setTracked((previous) => applyResourceFailure(previous, request, error));
        }
      });
    return () => controller.abort();
  }, [key, load, revision]);

  return tracked.resource.key === key
    ? { ...tracked.resource, refresh }
    : {
        key,
        data: null,
        loading: true,
        refreshing: false,
        stale: false,
        error: null,
        fetchedAt: null,
        revision,
        refresh,
      };
}
