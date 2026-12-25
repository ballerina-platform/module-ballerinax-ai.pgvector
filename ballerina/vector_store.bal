// Copyright (c) 2025 WSO2 LLC (http://www.wso2.com).
//
// WSO2 LLC. licenses this file to you under the Apache License,
// Version 2.0 (the "License"); you may not use this file except
// in compliance with the License.
// You may obtain a copy of the License at
//
// http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing,
// software distributed under the License is distributed on an
// "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
// KIND, either express or implied.  See the License for the
// specific language governing permissions and limitations
// under the License.

import ballerina/ai;
import ballerina/sql;
import ballerina/uuid;
import ballerinax/postgresql;
import ballerinax/postgresql.driver as _;

# Pgvector Vector Store implementation with support for Dense, Sparse, and Hybrid vector search modes.
#
# This class implements the ai:VectorStore interface and integrates with the Pgvector vector database
# to provide functionality for vector upsert, query, and deletion.
#
public isolated class VectorStore {
    *ai:VectorStore;
    final postgresql:Client dbClient;
    private final int vectorDimension;
    private string tableName;
    private final ai:VectorStoreQueryMode embeddingType;
    private final SimilarityMetric similarityMetric;

    # Initializes the pgvector vector store with the provided configuration.
    #
    # + host - The host name of the database
    # + user - The username of the database
    # + password - The password of the database
    # + database - The name of the database
    # + tableName - The name of the table. Names are not case-sensitive,
    # so `MyTable` and `mytable` refer to the same table
    # + port - The port number of the database
    # + options - Additional set of configurations for the database
    # + connectionPool - Properties to configure connection pool
    # + configs - Contains configuration for database connections and other necessary parameters
    public isolated function init(
            @display {label: "Host name"} string host, 
            @display {label: "Username"} string user, 
            @display {label: "Password"} string password, 
            @display {label: "Database name"} string database,
            @display {label: "Table name"} string tableName = "vector_store", 
            @display {label: "Port number"} int port = 5432,  
            @display {label: "Additional set of configurations for the database"} postgresql:Options options = {},
            @display {label: "Properties to configure connection pool"} sql:ConnectionPool connectionPool = {}, 
            @display {label: "Configurations for the vector store"} Configuration configs = {}) returns ai:Error? {
        do {
            check validateTableName(tableName);
            self.dbClient = check new (host, user, password, database, port, options, connectionPool);
            self.vectorDimension = configs.vectorDimension;
            self.embeddingType = configs.embeddingType;
            self.tableName = tableName;
            self.similarityMetric = configs.similarityMetric;
            lock {
                check self.initializeDatabase(self.tableName);
            }
        } on fail error err {
            return error("failed to initialize the vector store", err);
        }
    }

    # Adds vector entries to the vector store database.
    #
    # + entries - Array of vector entries to be added
    #
    # + return - Returns an `ai:Error` if the operation fails, otherwise returns nil
    public isolated function add(ai:VectorEntry[] entries) returns ai:Error? {
        lock {
            if entries.length() == 0 {
                return;
            }
            EntryColumns denseEntries = {};
            EntryColumns sparseEntries = {};
            foreach ai:VectorEntry item in entries.cloneReadOnly() {
                ai:Embedding embedding = item.embedding;
                string embeddings = embedding is ai:SparseVector ?
                    serializeSparseEmbedding(embedding, self.vectorDimension) : embedding.toJsonString();
                string id = item.id ?: uuid:createRandomUuid();
                map<anydata> metadata = item.chunk.metadata !is () ? check item.chunk.metadata.cloneWithType() : {};
                metadata["type"] = item.chunk.'type;
                EntryColumns columns = embedding is ai:SparseVector ? sparseEntries : denseEntries;
                columns.ids.push(id);
                columns.embeddings.push(embeddings);
                columns.contents.push(item.chunk.content.toString());
                columns.metadata.push(metadata.toJsonString());
            }
            // Each column is sent as a single array parameter, which keeps the insert to one statement
            // without hitting the bind parameter limit for large batches.
            string columnType = self.embeddingType == ai:SPARSE ? "sparsevec" : "vector";
            sql:ParameterizedQuery[] selects = [];
            if denseEntries.ids.length() > 0 {
                selects.push(unnestEntries(denseEntries, "vector", columnType));
            }
            if sparseEntries.ids.length() > 0 {
                selects.push(unnestEntries(sparseEntries, "sparsevec", columnType));
            }
            sql:ParameterizedQuery query = sql:queryConcat(
                rawQuery(string `INSERT INTO ${self.tableName} (id, embedding, content, metadata) `),
                joinQueries(selects, " UNION ALL "));
            _ = check self.dbClient->execute(query);
            return;
        } on fail error err {
            return error("failed to add entries to the vector store", err);
        }
    }

    # Deletes vector entries from the vector store database by ID(s).
    #
    # + ids - Single ID or array of IDs to delete
    #
    # + return - Returns an `ai:Error` if the operation fails, otherwise returns nil
    public isolated function delete(string|string[] ids) returns ai:Error? {
        lock {
            string[] idList = ids is string[] ? ids.cloneReadOnly() : [ids];
            if idList.length() == 0 {
                return;
            }
            sql:ParameterizedQuery query = sql:queryConcat(
                rawQuery(string `DELETE FROM ${self.tableName} WHERE id = ANY(`), `${idList}::varchar[])`);
            _ = check self.dbClient->execute(query);
        } on fail error err {
            return error("failed to delete entry from the vector store", err);
        }
    }

    # Queries the vector store for matches to the given query embedding and filters.
    #
    # + query - The vector store query containing embedding and optional filters
    #
    # + return - Returns an array of `ai:VectorMatch` results or an `ai:Error` if the operation fails
    public isolated function query(ai:VectorStoreQuery query) returns ai:VectorMatch[]|ai:Error {
        ai:VectorMatch[] finalMatches = [];
        lock {
            if query.topK == 0 {
                return error("Invalid value for topK. The value cannot be 0.");
            }
            ai:VectorMatch[] matches = [];
            ai:Embedding? embedding = query.cloneReadOnly().embedding;
            ai:MetadataFilters? filters = query.cloneReadOnly().filters;
            sql:ParameterizedQuery whereClause = filters !is () ?
                sql:queryConcat(` WHERE `, check generateFilter(filters)) : ``;
            sql:ParameterizedQuery limitClause = query.topK > -1 ? ` LIMIT ${query.topK}` : ``;
            sql:ParameterizedQuery columns = `
                id::text AS id,
                embedding::text AS embedding,
                content::text AS content,
                metadata::json AS metadata`;
            sql:ParameterizedQuery queryValue;
            if embedding is () {
                queryValue = sql:queryConcat(
                    `SELECT `, columns, rawQuery(string ` FROM ${self.tableName}`), whereClause, limitClause);
            } else {
                string embeddings = embedding is ai:SparseVector ?
                    serializeSparseEmbedding(embedding, self.vectorDimension) : embedding.toJsonString();
                sql:ParameterizedQuery queryEmbedding = embedding is ai:SparseVector ?
                    `${embeddings}::sparsevec` : `${embeddings}::vector`;
                queryValue = sql:queryConcat(
                    `SELECT * FROM (SELECT `, columns,
                    rawQuery(string `, (1 - (embedding ${self.similarityMetric} `), queryEmbedding, `)) AS similarity`,
                    rawQuery(string ` FROM ${self.tableName}`), whereClause,
                    `) t WHERE similarity IS NOT NULL AND NOT similarity = 'NaN'::float ORDER BY similarity DESC`,
                    limitClause);
            }
            stream<SearchResult, sql:Error?> resultStream = self.dbClient->query(queryValue);
            check from SearchResult item in resultStream
                do {
                    json? metaJson = item["metadata"];
                    Metadata? metadata = metaJson is () ? () : check metaJson.cloneWithType(Metadata);
                    ai:Embedding parsedEmbedding = self.embeddingType == ai:SPARSE
                        ? check deserializeSparseEmbedding(item.embedding, self.vectorDimension.cloneReadOnly())
                        : check item.embedding.fromJsonStringWithType();
                    ai:TextChunk chunk = {
                        content: item["content"] is string ? <string>item["content"] : "",
                        metadata: metadata !is () ? check metadata.cloneWithType() : ()
                    };
                    matches.push({
                        id: item.id,
                        embedding: parsedEmbedding,
                        chunk,
                        similarityScore: item["similarity"] is float ?
                            <float>item["similarity"] : 0.0
                    });
                };
            finalMatches = matches.cloneReadOnly();
        } on fail var err {
            return error("failed to query the vector store", err);
        }
        return finalMatches;
    }

    isolated function initializeDatabase(string tableName) returns error? {
        _ = check self.dbClient->execute(`CREATE EXTENSION IF NOT EXISTS vector`);

        sql:ParameterizedQuery parameterizedQuery = ``;
        string query = string `
            CREATE TABLE IF NOT EXISTS ${tableName} (
                id VARCHAR PRIMARY KEY,
                content TEXT,
                embedding ${self.embeddingType == ai:SPARSE ? "sparsevec" : "vector"}(${self.vectorDimension}),
                metadata JSONB
            )`;
        parameterizedQuery.strings = [query];
        _ = check self.dbClient->execute(parameterizedQuery);

        string opClass = self.embeddingType == ai:SPARSE ? "sparsevec_cosine_ops" : "vector_cosine_ops";
        query = string `
            CREATE INDEX IF NOT EXISTS ${tableName}_embedding_idx
            ON ${tableName}
            USING hnsw (embedding ${opClass});
        `;
        parameterizedQuery.strings = [query];
        _ = check self.dbClient->execute(parameterizedQuery);
    }
}
