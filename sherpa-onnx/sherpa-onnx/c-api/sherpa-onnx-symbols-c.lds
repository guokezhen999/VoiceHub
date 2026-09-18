{
  global:
    SherpaOnnx*;
    # For offline punctuation.
    SherpaOffline*;

    SherpaOnnxCreateOnlineQwen3AsrRecognizer;
    SherpaOnnxDestroyOnlineQwen3AsrRecognizer;
    SherpaOnnxCreateOnlineQwen3AsrStream;
    SherpaOnnxDestroyOnlineQwen3AsrStream;
    SherpaOnnxOnlineQwen3AsrStreamSetOption;
    SherpaOnnxOnlineQwen3AsrAcceptWaveform;
    SherpaOnnxOnlineQwen3AsrInputFinished;
    SherpaOnnxIsOnlineQwen3AsrStreamReady;
    SherpaOnnxDecodeOnlineQwen3AsrStream;
    SherpaOnnxGetOnlineQwen3AsrResult;
    SherpaOnnxDestroyOnlineQwen3AsrResult;
    SherpaOnnxResetOnlineQwen3AsrStream;

  local:
    *;
};
