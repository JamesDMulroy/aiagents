import argparse
import json
import sqlite3


def main():
    try:
        parser = argparse.ArgumentParser()
        parser.add_argument("--db", required=True)
        parser.add_argument("--cwd", required=True)
        parser.add_argument("--since-ms", required=True, type=int)
        options = parser.parse_args()

        database_uri = "file:" + options.db + "?mode=ro"
        connection = sqlite3.connect(database_uri, uri=True)
        try:
            row = connection.execute(
                """
                SELECT id, directory, title, model, time_busy, time_idle,
                       tokens_input, tokens_output, tokens_cache_read
                FROM session_v2
                WHERE lower(replace(directory, '\\', '/')) =
                      lower(replace(?, '\\', '/'))
                  AND (time_created >= ? OR time_updated >= ?)
                ORDER BY time_created DESC
                LIMIT 1
                """,
                (options.cwd, options.since_ms, options.since_ms),
            ).fetchone()
        finally:
            connection.close()

        if row is None:
            print("{}")
            return

        model_data = json.loads(row[3] or "{}")
        print(json.dumps({
            "id": row[0],
            "title": row[2],
            "directory": row[1],
            "model": model_data.get("id", ""),
            "busy": (row[4] or 0) > (row[5] or 0),
            "tokens": sum(value or 0 for value in row[6:9]),
        }))
    except Exception:
        print("{}")


if __name__ == "__main__":
    main()
