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
import ballerina/lang.regexp;
import ballerina/sql;

isolated function deserializeSparseEmbedding(string embedding, int dimension) returns ai:SparseVector|error {
    int? indexOf = embedding.indexOf("}");
    string vector = embedding.substring(1, indexOf !is () ? indexOf : embedding.length() - 3);
    string[] parts = regexp:split(re `,`, vector);
    int[] indices = from int index in 0 ... dimension
        select index;
    float[] values = [];
    foreach string part in parts {
        string[] indexValue = regexp:split(re `:`, part);
        int index = check int:fromString(indexValue[0]);
        if indices.indexOf(index - 1) != () {
            _ = indices.remove(index - 1);
        }
        values.push(check float:fromString(indexValue[1]));
    }
    return {
        indices,
        values
    };
}

isolated function serializeSparseEmbedding(ai:SparseVector embedding, int dimension) returns string {
    string vector = "{";
    int count = 0;
    foreach int index in embedding.indices {
        float value = embedding.values[count];
        count += 1;
        int oneBasedIndex = index + 1;
        vector += string `${oneBasedIndex}:${value}`;
        if index != embedding.indices[embedding.indices.length() - 1] {
            vector += ",";
        }
    }
    vector += string `}/${dimension}`;
    return vector;
}

isolated function generateOperator(ai:MetadataFilterOperator operator) returns string|ai:Error {
    match operator {
        ai:EQUAL => {
            return "=";
        }
        ai:NOT_EQUAL => {
            return "!=";
        }
        ai:GREATER_THAN => {
            return ">";
        }
        ai:LESS_THAN => {
            return "<";
        }
        ai:GREATER_THAN_OR_EQUAL => {
            return ">=";
        }
        ai:LESS_THAN_OR_EQUAL => {
            return "<=";
        }
    }
    return error ai:Error(string `unsupported metadata filter operator '${operator}'`);
}

isolated function generateFilter(ai:MetadataFilters|ai:MetadataFilter node) returns sql:ParameterizedQuery|ai:Error {
    if node is ai:MetadataFilter {
        sql:ParameterizedQuery operator = rawQuery(string ` ${check generateOperator(node.operator)} `);
        string key = node.key;
        json value = node.value;
        if value is string {
            return sql:queryConcat(`metadata->>${key}`, operator, `${value}`);
        }
        string jsonValue = value.toJsonString();
        return sql:queryConcat(`metadata->${key}`, operator, `${jsonValue}::jsonb`);
    }
    if node.filters.length() == 0 {
        return error ai:Error("metadata filter group must contain at least one filter");
    }
    sql:ParameterizedQuery[] filters = [];
    foreach ai:MetadataFilters|ai:MetadataFilter child in node.filters {
        filters.push(check generateFilter(child));
    }
    string condition = string ` ${node.condition.toString().toUpperAscii()} `;
    return sql:queryConcat(`(`, joinQueries(filters, condition), `)`);
}

isolated function unnestEntries(EntryColumns columns, string embeddingType, string columnType)
        returns sql:ParameterizedQuery {
    string[] ids = columns.ids;
    string[] embeddings = columns.embeddings;
    string[] contents = columns.contents;
    string[] metadata = columns.metadata;
    return sql:queryConcat(
        rawQuery(string `SELECT id, embedding::${embeddingType}::${columnType}, content, metadata::jsonb `),
        `FROM unnest(${ids}::varchar[], ${embeddings}::text[], ${contents}::text[], ${metadata}::text[])
            AS entries(id, embedding, content, metadata)`);
}

// Joins the queries in a single pass, since repeated `sql:queryConcat` calls copy the whole query each time.
isolated function joinQueries(sql:ParameterizedQuery[] queries, string separator) returns sql:ParameterizedQuery {
    string[] strings = [""];
    sql:Value[] insertions = [];
    foreach int i in 0 ..< queries.length() {
        sql:ParameterizedQuery query = queries[i];
        int last = strings.length() - 1;
        strings[last] = strings[last] + (i == 0 ? "" : separator) + query.strings[0];
        strings.push(...query.strings.slice(1));
        insertions.push(...query.insertions);
    }
    sql:ParameterizedQuery result = ``;
    result.strings = strings.cloneReadOnly();
    result.insertions = insertions;
    return result;
}

// Creates a query from a trusted SQL fragment. Never pass user-controlled values to this function.
isolated function rawQuery(string query) returns sql:ParameterizedQuery {
    sql:ParameterizedQuery parameterizedQuery = ``;
    parameterizedQuery.strings = [query];
    return parameterizedQuery;
}

isolated function validateTableName(string tableName) returns error? {
    // PostgreSQL silently truncates identifiers longer than 63 bytes, which could make two stores share a table.
    if !re `[A-Za-z_][A-Za-z0-9_]{0,62}`.isFullMatch(tableName) {
        return error(string `invalid table name '${tableName}': use up to 63 letters, digits and underscores, ` +
            "not starting with a digit");
    }
}
