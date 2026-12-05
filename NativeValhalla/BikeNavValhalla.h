#ifndef BIKENAV_VALHALLA_H
#define BIKENAV_VALHALLA_H

#ifdef __cplusplus
extern "C" {
#endif

#define BIKENAV_EXPORT __attribute__((visibility("default")))
typedef void (*BikeNavGraphStage)(const char *stage, long long bytes, void *context);
BIKENAV_EXPORT int bikenav_build_graph(const char *config_path, const char *source_path,
                                       const char *directory, double south, double west,
                                       double north, double east, BikeNavGraphStage stage,
                                       void *context, char **error);
BIKENAV_EXPORT char *bikenav_route_graph(const char *config_path, const char *directory,
                                        const char *request, char **error);
BIKENAV_EXPORT char *bikenav_trace_graph(const char *config_path, const char *directory,
                                         const char *request, char **error);
BIKENAV_EXPORT void bikenav_free_graph_string(char *string);

#ifdef __cplusplus
}
#endif
#endif
