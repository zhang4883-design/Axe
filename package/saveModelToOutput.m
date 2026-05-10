function destFile = saveModelToOutput(mdl, outputDir)
%SAVEMODELTOOUTPUT Copy the model .slx to the output directory.
%   destFile = saveModelToOutput(mdl, outputDir)
%
%   Saves the model to outputDir/models/<mdl>.slx. Creates the models/
%   subdirectory if it doesn't exist. The model must be loaded.
%
%   Inputs:
%     mdl       — name of the loaded Simulink model
%     outputDir — base output directory (e.g., 'C:/out/chapter_01')
%
%   Returns the full path to the copied .slx file.
%
%   Usage:
%     destFile = saveModelToOutput('induction_motor_dq', outputDir);

modelsDir = fullfile(outputDir, 'models');
if ~isfolder(modelsDir)
    mkdir(modelsDir);
end

srcFile = which(mdl);
if isempty(srcFile)
    error('saveModelToOutput:notFound', 'Model "%s" not found on path.', mdl);
end

destFile = fullfile(modelsDir, [mdl '.slx']);
copyfile(srcFile, destFile);
fprintf('saveModelToOutput: %s\n', destFile);
end
